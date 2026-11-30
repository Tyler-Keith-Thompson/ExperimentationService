import Afluent
import AsyncAlgorithms

/// The one API app code asks for a flag's value, whichever vendor answers behind it.
///
/// An override in the client's ``OverrideStore`` comes first, then the vendor's answer. A flag
/// with neither, or whose vendor fails to resolve it, has its default value, so evaluating never
/// fails.
///
/// ```swift
/// let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
/// client.value(of: FeatureFlag("new-checkout", default: false))  // true
/// ```
///
/// ``values(of:in:)`` streams a flag's value as the vendor's values and the overrides change.
public struct FlagClient: Sendable {
    /// The vendor that resolves flags.
    public let vendor: any Vendor
    /// The overrides that take the place of the vendor's answers.
    public let overrides: any OverrideStore

    /// A client of `vendor`, with `overrides` above it.
    ///
    /// - Parameters:
    ///   - vendor: The vendor that resolves flags.
    ///   - overrides: The overrides that take the place of the vendor's answers; an empty
    ///     ``InMemoryOverrideStore`` unless given.
    public init(vendor: any Vendor, overrides: any OverrideStore = InMemoryOverrideStore()) {
        self.vendor = vendor
        self.overrides = overrides
    }

    /// The value of `flag` for `context`, and why it has it.
    ///
    /// An override that `flag`'s type can't hold, such as one an app's own store kept from before
    /// the flag's type changed, is ignored, and the vendor is asked.
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: `flag`'s override, else the vendor's answer, else `flag`'s default value with
    ///   the reason the vendor's answer wasn't used.
    public func evaluation<Value>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> FlagEvaluation<Value> {
        if let override = overrides.value(forKey: flag.key), let value = try? Value(flagValue: override) {
            return FlagEvaluation(value: value, reason: .override)
        }
        let answer: FlagValue?
        do {
            answer = try vendor.resolve(flag.key, in: context)
        } catch {
            return FlagEvaluation(value: flag.defaultValue, reason: .error(.vendorFailure))
        }
        guard let answer else {
            return FlagEvaluation(value: flag.defaultValue, reason: .default)
        }
        do {
            return FlagEvaluation(value: try Value(flagValue: answer), reason: .resolved)
        } catch {
            return FlagEvaluation(value: flag.defaultValue, reason: .error(.typeMismatch))
        }
    }

    /// The value of `flag` for `context`: its override, the vendor's answer, or `flag`'s default
    /// value.
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: `flag`'s override, else the vendor's answer, else `flag`'s default value.
    public func value<Value>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> Value {
        evaluation(of: flag, in: context).value
    }

    /// The value of `flag` for `context`, then its value again each time it changes.
    ///
    /// Each value is resolved as ``value(of:in:)`` resolves it, after every change the vendor or
    /// the override store reports for `flag`'s key, so a key the vendor stops answering for, or
    /// fails to resolve, gives `flag`'s default value. A value equal to the one before it isn't
    /// repeated. Nothing is resolved until the first element is requested, and each iteration
    /// resolves on its own.
    ///
    /// ```swift
    /// for try await isOn in client.values(of: FeatureFlag("new-checkout", default: false)) {
    ///     checkoutButton.isHidden = !isOn
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: A sequence of the flag's values, which ends when both the vendor's
    ///   ``Vendor/changes`` and the overrides' ``OverrideStore/changes`` end. An
    ///   ``InMemoryOverrideStore``'s never end.
    /// - Throws: Whatever either ``Vendor/changes`` or ``OverrideStore/changes`` throws.
    ///   Cancelling the iterating task ends the sequence, or throws `CancellationError` from it.
    /// - Complexity: One resolve per change reported for `flag`'s key.
    public func values<Value: Equatable>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> some AsyncSequence<Value, any Error> {
        // Afluent has no operator to put one sequence after another, to interleave two or to drop
        // repeats, so `chain`, `merge` and `removeDuplicates` come from swift-async-algorithms.
        Deferred {
            // Listen to both before resolving the current value, so a change made in between is
            // heard.
            let vendorChanges = AsyncIteratorSequence(vendor.changes.makeAsyncIterator())
            let overrideChanges = AsyncIteratorSequence(overrides.changes.makeAsyncIterator())
            return chain(
                Just(value(of: flag, in: context)),
                merge(vendorChanges, overrideChanges)
                    .filter { $0 == flag.key }
                    .map { _ in value(of: flag, in: context) }
            )
        }
        .removeDuplicates { previous, next in previous == next }
    }

    /// Overrides `flag` with `value`, after checking that `flag`'s type can hold it, and reports
    /// the change to the listeners of `flag`'s ``values(of:in:)``.
    ///
    /// ```swift
    /// try client.setOverride(.bool(true), for: FeatureFlag("new-checkout", default: false))
    /// ```
    ///
    /// - Parameters:
    ///   - value: The override.
    ///   - flag: The flag to override.
    /// - Throws: ``TypeMismatch`` when `flag`'s type can't hold `value`; nothing is stored then.
    public func setOverride<Value>(_ value: FlagValue, for flag: FeatureFlag<Value>) throws(TypeMismatch) {
        _ = try Value(flagValue: value)
        overrides.updateValue(value, forKey: flag.key)
    }

    /// Removes `flag`'s override, so the vendor answers for it again.
    ///
    /// - Parameter flag: The flag whose override to remove.
    public func removeOverride<Value>(for flag: FeatureFlag<Value>) {
        overrides.removeValue(forKey: flag.key)
    }

    /// Removes every override, so the vendor answers for every flag again.
    public func removeAllOverrides() {
        overrides.removeAll()
    }
}
