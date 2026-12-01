// Each test is self-contained. The broken vendors below are fixtures, written by hand: each breaks
// one rule the check pins, the way a real vendor might. A test that expects issues matches each
// one against the exact comments it expects, so an issue it didn't expect fails it, and confirms
// how many matched, so one it expected and didn't get fails it too. No test sleeps: the ones that
// stop a waiting check cancel it once a gate says the check reached the wait.

import Afluent
import FeatureFlags
import FeatureFlagsTesting
import Synchronization
import Testing

@Suite("VendorConformance", .timeLimit(.minutes(1)))
struct VendorConformanceTests {
    @Test("StaticVendor, updated only where values differ, keeps every rule")
    func staticVendorPasses() async {
        let sut = VendorConformance(
            makeVendor: { values in StaticVendor(values) },
            replaceValues: { vendor, values in
                for (key, value) in values where vendor.values[key] != value {
                    vendor.updateValue(value, forKey: key)
                }
                for key in vendor.values.keys where values[key] == nil {
                    vendor.removeValue(forKey: key)
                }
            }
        )

        await sut.check()
    }

    @Test("A vendor whose resolve gives the old value after reporting a key breaks the reporting rule")
    func staleResolve() async {
        let sut = VendorConformance(
            makeVendor: { values in StaleVendor(values) },
            replaceValues: { vendor, values in vendor.replaceValues(with: values) }
        )
        let rule = "Rule: report each key whose value changed, after its new value is in place."
        let expected: Set<String> = [
            "vendor-conformance.added was reported, but resolving it gave nil rather than string(\"added\"). \(rule)",
            "vendor-conformance.changed was reported, but resolving it gave int(1) rather than int(2). \(rule)",
            "vendor-conformance.marker was reported, but resolving it gave nil rather than bool(true). \(rule)",
            "vendor-conformance.removed was reported, but resolving it gave string(\"removed\") rather than nil. \(rule)"
        ]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await sut.check()
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()) else { return false }
                matched()
                return true
            }
        }
    }

    @Test("A vendor that doesn't report a removed key breaks the reporting rule")
    func unreportedRemoval() async {
        let sut = VendorConformance(
            makeVendor: { values in RemovalBlindVendor(values) },
            replaceValues: { vendor, values in vendor.replaceValues(with: values) }
        )
        let rule = "Rule: report each key whose value changed, after its new value is in place."
        let expected: Set<String> = ["vendor-conformance.removed changed, but wasn't reported. \(rule)"]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await sut.check()
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()) else { return false }
                matched()
                return true
            }
        }
    }

    @Test("A vendor that reports unchanged keys breaks the rule of reporting only changes, once each")
    func unchangedKeys() async {
        let sut = VendorConformance(
            makeVendor: { values in EveryKeyVendor(values) },
            replaceValues: { vendor, values in vendor.replaceValues(with: values) }
        )
        let rule = "Rule: report only keys whose value changed, each once per change."
        let expected: Set<String> = [
            "vendor-conformance.added was reported 2 times for one change. \(rule)",
            "vendor-conformance.changed was reported 2 times for one change. \(rule)",
            "vendor-conformance.kept was reported, but its value never changed. \(rule)"
        ]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await sut.check()
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()) else { return false }
                matched()
                return true
            }
        }
    }

    @Test("A vendor whose changes never end breaks the rule of ending once released, when the check is cancelled")
    func neverEnding() async {
        // makeVendor's second call makes the vendor the check releases.
        let madeVendors = Atomic<Int>(0)
        let releasing = SingleValueSubject<Void>()
        let sut = VendorConformance(
            makeVendor: { values in
                if madeVendors.add(1, ordering: .relaxed).newValue == 2 {
                    try? releasing.send()
                }
                return NeverEndingVendor(values)
            },
            replaceValues: { vendor, values in vendor.replaceValues(with: values) }
        )
        let rule = "Rule: end changes once the vendor is released."
        let expected: Set<String> = ["changes didn't end once the vendor was released: the check waited until it was cancelled. \(rule)"]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await withTaskGroup { group in
                    group.addTask { await sut.check() }
                    try? await releasing.execute()
                    group.cancelAll()
                }
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()) else { return false }
                matched()
                return true
            }
        }
    }

    @Test("A vendor whose changes report nothing breaks the reporting rule, when the check is cancelled")
    func neverReporting() async {
        let made = SingleValueSubject<Void>()
        let sut = VendorConformance(
            makeVendor: { values in
                try? made.send()
                return MuteVendor(values)
            },
            replaceValues: { vendor, values in vendor.replaceValues(with: values) }
        )
        let rule = "Rule: report each key whose value changed, after its new value is in place."
        let expected: Set<String> = ["changes hadn't reported vendor-conformance.marker when the check was cancelled. \(rule)"]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await withTaskGroup { group in
                    group.addTask { await sut.check() }
                    try? await made.execute()
                    group.cancelAll()
                }
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()) else { return false }
                matched()
                return true
            }
        }
    }

    @Test("A vendor whose changes throw CancellationError when cancelled breaks the rule of ending once released, not of throwing")
    func releasedChangesThrowOnCancel() async {
        // makeVendor's second call makes the vendor the check releases.
        let madeVendors = Atomic<Int>(0)
        let releasing = SingleValueSubject<Void>()
        let sut = VendorConformance(
            makeVendor: { values in
                if madeVendors.add(1, ordering: .relaxed).newValue == 2 {
                    try? releasing.send()
                }
                return CancellationThrowingVendor(values)
            },
            replaceValues: { vendor, values in vendor.replaceValues(with: values) }
        )
        let rule = "Rule: end changes once the vendor is released."
        let expected: Set<String> = ["changes didn't end once the vendor was released: the check waited until it was cancelled. \(rule)"]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await withTaskGroup { group in
                    group.addTask { await sut.check() }
                    try? await releasing.execute()
                    group.cancelAll()
                }
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()) else { return false }
                matched()
                return true
            }
        }
    }

    @Test("A vendor whose changes report nothing and throw CancellationError when cancelled breaks the reporting rule, not by throwing")
    func unreportedChangesThrowOnCancel() async {
        let made = SingleValueSubject<Void>()
        let sut = VendorConformance(
            makeVendor: { values in
                try? made.send()
                return CancellationThrowingVendor(values)
            },
            // The vendor never hears the replacements, so its changes report nothing.
            replaceValues: { _, _ in }
        )
        let rule = "Rule: report each key whose value changed, after its new value is in place."
        let expected: Set<String> = ["changes hadn't reported vendor-conformance.marker when the check was cancelled. \(rule)"]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await withTaskGroup { group in
                    group.addTask { await sut.check() }
                    try? await made.execute()
                    group.cancelAll()
                }
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()) else { return false }
                matched()
                return true
            }
        }
    }

    @Test("A vendor whose values change but whose changes end at once breaks the reporting rule")
    func changesEndAtOnce() async {
        let sut = VendorConformance(
            makeVendor: { values in SilentVendor(values) },
            replaceValues: { vendor, values in vendor.replaceValues(with: values) }
        )
        let rule = "Rule: report each key whose value changed, after its new value is in place."
        let expected: Set<String> = ["changes ended before reporting vendor-conformance.marker. \(rule)"]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await sut.check()
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()) else { return false }
                matched()
                return true
            }
        }
    }

    @Test("A vendor whose changes throw breaks the reporting rule, and the rule of ending once released")
    func changesThrow() async {
        let sut = VendorConformance(
            makeVendor: { values in FailingChangesVendor(values) },
            replaceValues: { vendor, values in vendor.replaceValues(with: values) }
        )
        let reportingRule = "Rule: report each key whose value changed, after its new value is in place."
        let endingRule = "Rule: end changes once the vendor is released."
        let expected: Set<String> = [
            "changes threw before reporting vendor-conformance.marker. \(reportingRule)",
            "changes threw once the vendor was released, rather than ending. \(endingRule)"
        ]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await sut.check()
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()),
                      issue.error is ChangesFailed else { return false }
                matched()
                return true
            }
        }
    }

    @Test("An error from makeVendor is recorded and stops the check")
    func makeVendorThrows() async {
        let sut = VendorConformance<StaticVendor>(
            makeVendor: { _ in throw MakeVendorFailed() },
            replaceValues: { vendor, values in
                for (key, value) in values {
                    vendor.updateValue(value, forKey: key)
                }
            }
        )
        let expected: Set<String> = ["makeVendor threw, so the check stopped."]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await sut.check()
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()), issue.error is MakeVendorFailed else { return false }
                matched()
                return true
            }
        }
    }

    @Test("An error from replaceValues is recorded and stops the check")
    func replaceValuesThrows() async {
        let sut = VendorConformance(
            makeVendor: { values in StaticVendor(values) },
            replaceValues: { _, _ in throw ReplaceValuesFailed() }
        )
        let expected: Set<String> = ["replaceValues threw, so the check stopped."]

        await confirmation(expectedCount: expected.count) { matched in
            await withKnownIssue {
                await sut.check()
            } matching: { issue in
                guard expected.contains(issue.comments.map(\.rawValue).joined()), issue.error is ReplaceValuesFailed else { return false }
                matched()
                return true
            }
        }
    }
}

private struct MakeVendorFailed: Error {}
private struct ReplaceValuesFailed: Error {}
private struct ChangesFailed: Error {}

/// Reports the keys a replacement changes, but resolves with the values it was made with.
private final class StaleVendor: Vendor {
    private let store: FlagValueStore
    private let initialValues: [String: FlagValue]

    var changes: AnyAsyncSequence<String> { store.changes }

    init(_ values: [String: FlagValue]) {
        store = FlagValueStore(values)
        initialValues = values
    }

    func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        initialValues[key]
    }

    func replaceValues(with values: [String: FlagValue]) {
        store.replaceValues(with: values)
    }
}

/// Reports the keys whose values a replacement adds or changes, and forgets the ones it removes.
private final class RemovalBlindVendor: Vendor {
    private let values: Mutex<[String: FlagValue]>
    private let changedKeys = PassthroughSubject<String>()

    var changes: AnyAsyncSequence<String> { changedKeys.eraseToAnyAsyncSequence() }

    init(_ values: [String: FlagValue]) {
        self.values = Mutex(values)
    }

    deinit {
        changedKeys.send(completion: .finished)
    }

    func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        values.withLock { $0[key] }
    }

    func replaceValues(with newValues: [String: FlagValue]) {
        let changed = values.withLock { values in
            let changed = newValues.keys.filter { values[$0] != newValues[$0] }
            values = newValues
            return changed.sorted()
        }
        for key in changed {
            changedKeys.send(key)
        }
    }
}

/// Reports every key a replacement holds or removes, whether or not its value changed.
private final class EveryKeyVendor: Vendor {
    private let store: FlagValueStore

    var changes: AnyAsyncSequence<String> { store.changes }

    init(_ values: [String: FlagValue]) {
        store = FlagValueStore(values)
    }

    func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        store[key]
    }

    func replaceValues(with values: [String: FlagValue]) {
        for key in Set(store.values.keys).union(values.keys).sorted() {
            if let value = values[key] {
                store.updateValue(value, forKey: key)
            } else {
                store.removeValue(forKey: key)
            }
        }
    }
}

/// Reports the keys a replacement changes through a subject it never finishes, so its changes
/// outlive it.
private final class NeverEndingVendor: Vendor {
    private let store: FlagValueStore
    private let changedKeys = PassthroughSubject<String>()

    var changes: AnyAsyncSequence<String> { changedKeys.eraseToAnyAsyncSequence() }

    init(_ values: [String: FlagValue]) {
        store = FlagValueStore(values)
    }

    func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        store[key]
    }

    func replaceValues(with values: [String: FlagValue]) {
        for key in store.replaceValues(with: values) {
            changedKeys.send(key)
        }
    }
}

/// Reports the keys a replacement changes through a subject it never finishes, read through a
/// subscription whose wait throws CancellationError when cancelled, so its changes outlive it and
/// throw rather than end when their reader is cancelled.
private final class CancellationThrowingVendor: Vendor {
    private let store: FlagValueStore
    private let changedKeys = PassthroughSubject<String>()

    var changes: AnyAsyncSequence<String> {
        AsyncIteratorSequence(changedKeys.makeSubscription()).eraseToAnyAsyncSequence()
    }

    init(_ values: [String: FlagValue]) {
        store = FlagValueStore(values)
    }

    func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        store[key]
    }

    func replaceValues(with values: [String: FlagValue]) {
        for key in store.replaceValues(with: values) {
            changedKeys.send(key)
        }
    }
}

/// Replaces its values, but its changes never report a key, nor end.
private final class MuteVendor: Vendor {
    private let store: FlagValueStore
    private let changedKeys = PassthroughSubject<String>()

    var changes: AnyAsyncSequence<String> { changedKeys.eraseToAnyAsyncSequence() }

    init(_ values: [String: FlagValue]) {
        store = FlagValueStore(values)
    }

    func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        store[key]
    }

    func replaceValues(with values: [String: FlagValue]) {
        store.replaceValues(with: values)
    }
}

/// Replaces its values, but keeps the default changes, which end at once.
private final class SilentVendor: Vendor {
    private let store: FlagValueStore

    init(_ values: [String: FlagValue]) {
        store = FlagValueStore(values)
    }

    func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        store[key]
    }

    func replaceValues(with values: [String: FlagValue]) {
        store.replaceValues(with: values)
    }
}

/// Replaces its values, but its changes throw at once.
private final class FailingChangesVendor: Vendor {
    private let store: FlagValueStore

    var changes: AnyAsyncSequence<String> { Fail<String>(error: ChangesFailed()).eraseToAnyAsyncSequence() }

    init(_ values: [String: FlagValue]) {
        store = FlagValueStore(values)
    }

    func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        store[key]
    }

    func replaceValues(with values: [String: FlagValue]) {
        store.replaceValues(with: values)
    }
}
