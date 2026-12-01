import Afluent
import FeatureFlags
import Testing

// The check records Issues rather than throwing, so one run reports every rule a vendor breaks,
// each at the caller's line, the way `#expect` does. It ships with FeatureFlagsTesting because
// vendor authors call it from their own suites.
//
// It never waits on a clock. A vendor that never reports a key, or never ends `changes`, leaves the
// check suspended until the caller's suite time limit cancels it, and the check reads that
// cancellation as the rule's failure. Rejected: Afluent's sequence `timeout`, which needs a clock
// the caller would have to advance (a test clock) or a wall-clock wait in every passing run.

/// A check that a ``/FeatureFlags/Vendor`` keeps the rules a ``/FeatureFlags/FlagClient`` relies
/// on, for the vendor's own tests.
///
/// Give it a way to make the vendor with given values and a way to replace them, then call
/// ``check(sourceLocation:)`` from a test in a suite with a time limit:
///
/// ```swift
/// @Suite(.timeLimit(.minutes(1)))
/// struct RemoteConfigVendorTests {
///     @Test("RemoteConfigVendor keeps the rules of a vendor")
///     func conformance() async {
///         let conformance = VendorConformance(
///             makeVendor: { values in
///                 let vendor = RemoteConfigVendor()
///                 vendor.receive(values)
///                 return vendor
///             },
///             replaceValues: { vendor, values in vendor.receive(values) }
///         )
///
///         await conformance.check()
///     }
/// }
/// ```
///
/// The check records an issue in the calling test for each rule the vendor breaks:
///
/// - When its values are replaced, the vendor reports each key whose value the replacement adds,
///   changes or removes, and resolving a key as it is reported gives the new value.
/// - It reports no key whose value stayed the same, and no key more than once for one change.
/// - Its ``/FeatureFlags/Vendor/changes`` ends once the vendor is released.
///
/// The check relies on two things a vendor's `changes` must also do. It reports one
/// replacement's keys before any key of a later replacement, because the check stops reading at
/// the key a final replacement adds. And an iterator hears every change made after the iterator is
/// created, so `changes` subscribes when its iterator is made, not at the first `next()`: the
/// check makes the iterator, then replaces the values, then reads.
public struct VendorConformance<V: Vendor>: Sendable {
    private let vendorMaker: @Sendable ([String: FlagValue]) async throws -> V
    private let valuesReplacer: @Sendable (V, [String: FlagValue]) async throws -> Void
    private let context: EvaluationContext

    /// A check of the vendors `makeVendor` makes.
    ///
    /// - Parameters:
    ///   - context: The context the check resolves flags in.
    ///   - makeVendor: Makes a vendor answering with the given values, by key. The check releases
    ///     the vendor to see that its changes end, so the closure must not keep it.
    ///   - replaceValues: Replaces every value the vendor answers with by the given values, by
    ///     key, as the vendor's own source would, such as a new fetch.
    public init(
        context: EvaluationContext = EvaluationContext(),
        makeVendor: @escaping @Sendable ([String: FlagValue]) async throws -> V,
        replaceValues: @escaping @Sendable (V, [String: FlagValue]) async throws -> Void
    ) {
        vendorMaker = makeVendor
        valuesReplacer = replaceValues
        self.context = context
    }

    /// Checks the vendor against each rule, and records an issue in the running test for each one
    /// it breaks, saying which rule and what the check saw.
    ///
    /// A vendor that never reports a key it should, or whose changes never end, keeps the check
    /// waiting until the test is cancelled, so call it from a suite or test with a time limit
    /// (`.timeLimit(.minutes(1))`). The check then records which rule it was waiting on.
    ///
    /// An error from `makeVendor` or `replaceValues` is recorded too, and stops the check.
    ///
    /// - Parameter sourceLocation: Where the issues point; the caller's line by default.
    public func check(sourceLocation: SourceLocation = #_sourceLocation) async {
        do throws(StepFailure) {
            try await checkReplacement(sourceLocation: sourceLocation)
            // A cancelled task ends a released vendor's changes at once whether or not the vendor
            // would, so after a cancellation the last rule can't be judged.
            guard !Task.isCancelled else { return }
            try await checkRelease(sourceLocation: sourceLocation)
        } catch {
            Issue.record(error.underlying, "\(error.step) threw, so the check stopped.", sourceLocation: sourceLocation)
        }
    }

    private func checkReplacement(sourceLocation: SourceLocation) async throws(StepFailure) {
        let vendor = try await makeVendor(with: Self.initialValues)
        let changes = vendor.changes.makeAsyncIterator()
        // The iterator is made before the first replacement, so it hears every key from then on.
        async let heard = Self.listen(to: changes, resolvingWith: vendor, in: context)
        try await replaceValues(of: vendor, with: Self.replacedValues)
        // The marker changes alone, after every other key's change, so hearing it bounds the read.
        try await replaceValues(of: vendor, with: Self.markedValues)
        Self.recordIssues(in: await heard, sourceLocation: sourceLocation)
    }

    private func checkRelease(sourceLocation: SourceLocation) async throws(StepFailure) {
        var changes = try await changesOfReleasedVendor()
        let thrown: (any Error)?
        do {
            while try await changes.next() != nil {}
            thrown = nil
        } catch {
            thrown = error
        }
        // Cancellation is checked first: a sequence may end, or throw CancellationError, because
        // the check was cancelled, and either way the vendor's changes hadn't ended by themselves.
        if Task.isCancelled {
            Issue.record(
                "changes didn't end once the vendor was released: the check waited until it was cancelled. \(ConformanceRule.ends)",
                sourceLocation: sourceLocation
            )
        } else if let thrown {
            Issue.record(
                thrown,
                "changes threw once the vendor was released, rather than ending. \(ConformanceRule.ends)",
                sourceLocation: sourceLocation
            )
        }
    }

    // The vendor lives only inside this call, so returning releases it and leaves its iterator.
    private func changesOfReleasedVendor() async throws(StepFailure) -> AnyAsyncSequence<String>.AsyncIterator {
        try await makeVendor(with: Self.initialValues).changes.makeAsyncIterator()
    }

    private func makeVendor(with values: [String: FlagValue]) async throws(StepFailure) -> V {
        do {
            return try await vendorMaker(values)
        } catch {
            throw StepFailure(step: "makeVendor", underlying: error)
        }
    }

    private func replaceValues(of vendor: V, with values: [String: FlagValue]) async throws(StepFailure) {
        do {
            try await valuesReplacer(vendor, values)
        } catch {
            throw StepFailure(step: "replaceValues", underlying: error)
        }
    }

    private static func listen(
        to changes: AnyAsyncSequence<String>.AsyncIterator,
        resolvingWith vendor: V,
        in context: EvaluationContext
    ) async -> Hearing {
        var changes = changes
        var reports = [Report]()
        do {
            while let key = try await changes.next() {
                let resolved = Result { () throws(VendorError) in try vendor.resolve(key, in: context) }
                reports.append(Report(key: key, resolved: resolved))
                if key == ConformanceKey.marker {
                    return Hearing(reports: reports, end: .heardMarker)
                }
            }
            return Hearing(reports: reports, end: Task.isCancelled ? .cancelled : .ended)
        } catch {
            return Hearing(reports: reports, end: Task.isCancelled ? .cancelled : .threw(error))
        }
    }

    private static func recordIssues(in heard: Hearing, sourceLocation: SourceLocation) {
        let marker = ConformanceKey.marker
        switch heard.end {
        case .heardMarker:
            for key in changedKeys.sorted() where !heard.reportedKeys.contains(key) {
                Issue.record("\(key) changed, but wasn't reported. \(ConformanceRule.reports)", sourceLocation: sourceLocation)
            }
        case .ended:
            Issue.record("changes ended before reporting \(marker). \(ConformanceRule.reports)", sourceLocation: sourceLocation)
        case .threw(let error):
            Issue.record(error, "changes threw before reporting \(marker). \(ConformanceRule.reports)", sourceLocation: sourceLocation)
        case .cancelled:
            Issue.record(
                "changes hadn't reported \(marker) when the check was cancelled. \(ConformanceRule.reports)",
                sourceLocation: sourceLocation
            )
        }
        for report in heard.reports where !report.resolvesTo(markedValues[report.key]) {
            let expected = markedValues[report.key].text
            Issue.record(
                "\(report.key) was reported, but resolving it gave \(report.resolved.text) rather than \(expected). \(ConformanceRule.reports)",
                sourceLocation: sourceLocation
            )
        }
        for (key, count) in heard.reportCounts.sorted(by: { $0.key < $1.key }) {
            if !changedKeys.contains(key) {
                Issue.record(
                    "\(key) was reported, but its value never changed. \(ConformanceRule.reportsOnlyChanges)",
                    sourceLocation: sourceLocation
                )
            } else if count > 1 {
                Issue.record(
                    "\(key) was reported \(count) times for one change. \(ConformanceRule.reportsOnlyChanges)",
                    sourceLocation: sourceLocation
                )
            }
        }
    }
}

extension VendorConformance {
    fileprivate static var initialValues: [String: FlagValue] {
        [
            ConformanceKey.kept: .bool(true),
            ConformanceKey.changed: .int(1),
            ConformanceKey.removed: .string("removed")
        ]
    }

    fileprivate static var replacedValues: [String: FlagValue] {
        [
            ConformanceKey.kept: .bool(true),
            ConformanceKey.changed: .int(2),
            ConformanceKey.added: .string("added")
        ]
    }

    fileprivate static var markedValues: [String: FlagValue] {
        replacedValues.merging([ConformanceKey.marker: .bool(true)], uniquingKeysWith: { _, marker in marker })
    }

    /// Every key either replacement changes.
    fileprivate static var changedKeys: Set<String> {
        [ConformanceKey.changed, ConformanceKey.removed, ConformanceKey.added, ConformanceKey.marker]
    }
}

// File-level rather than nested: a generic type can't hold static stored properties, and its
// nested types are generic too, though these don't depend on the vendor's type.

/// The keys of the values the check gives the vendor. `kept` keeps its value throughout; the
/// first replacement adds `added`, changes `changed` and removes `removed`; the second adds `marker`.
private enum ConformanceKey {
    static let kept = "vendor-conformance.kept"
    static let changed = "vendor-conformance.changed"
    static let removed = "vendor-conformance.removed"
    static let added = "vendor-conformance.added"
    static let marker = "vendor-conformance.marker"
}

private enum ConformanceRule {
    static let reports = "Rule: report each key whose value changed, after its new value is in place."
    static let reportsOnlyChanges = "Rule: report only keys whose value changed, each once per change."
    static let ends = "Rule: end changes once the vendor is released."
}

/// One key the vendor reported, and what resolving it gave at that moment.
private struct Report: Sendable {
    let key: String
    let resolved: Result<FlagValue?, VendorError>

    func resolvesTo(_ expected: FlagValue?) -> Bool {
        resolved == .success(expected)
    }
}

/// How listening to a vendor's changes ended.
private enum HearingEnd: Sendable {
    case heardMarker
    case ended
    case threw(any Error)
    case cancelled
}

/// What a listener to the vendor's changes heard, and how its listening ended.
private struct Hearing: Sendable {
    let reports: [Report]
    let end: HearingEnd

    var reportedKeys: Set<String> {
        Set(reports.map(\.key))
    }

    var reportCounts: [String: Int] {
        reports.reduce(into: [:]) { counts, report in counts[report.key, default: 0] += 1 }
    }
}

/// An error thrown by one of the closures the check was given, and which one.
private struct StepFailure: Error {
    let step: String
    let underlying: any Error
}

extension Optional where Wrapped == FlagValue {
    /// The value as an issue shows it: `nil`, or the value.
    fileprivate var text: String {
        map { "\($0)" } ?? "nil"
    }
}

extension Result where Success == FlagValue?, Failure == VendorError {
    /// The answer as an issue shows it: the value, `nil`, or that resolving threw.
    fileprivate var text: String {
        switch self {
        case .success(let value): value.text
        case .failure: "a thrown VendorError"
        }
    }
}
