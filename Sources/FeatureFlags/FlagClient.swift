import Afluent
import AsyncAlgorithms

/// The one API app code asks for a flag's value, whichever vendor answers behind it.
///
/// A flag the vendor has no answer for, or fails to resolve, has its default value, so evaluating
/// never fails.
///
/// ```swift
/// let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
/// client.value(of: FeatureFlag("new-checkout", default: false))  // true
/// ```
///
/// ``values(of:in:)`` streams a flag's value as the vendor's values change.
public struct FlagClient: Sendable {
    /// The vendor that resolves flags.
    public let vendor: any Vendor

    /// A client of `vendor`.
    ///
    /// - Parameter vendor: The vendor that resolves flags.
    public init(vendor: any Vendor) {
        self.vendor = vendor
    }

    /// The value of `flag` for `context`, and why it has it.
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: The vendor's answer, or `flag`'s default value with the reason the vendor's
    ///   answer wasn't used.
    public func evaluation<Value>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> FlagEvaluation<Value> {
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

    /// The value of `flag` for `context`: the vendor's answer, or `flag`'s default value.
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: The vendor's answer, or `flag`'s default value.
    public func value<Value>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> Value {
        evaluation(of: flag, in: context).value
    }

    /// The value of `flag` for `context`, then its value again each time it changes.
    ///
    /// Each value is resolved as ``value(of:in:)`` resolves it, so a key the vendor stops
    /// answering for, or fails to resolve, gives `flag`'s default value. A value equal to the one
    /// before it isn't repeated. Nothing is resolved until the first element is requested, and
    /// each iteration resolves on its own.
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
    /// - Returns: A sequence of the flag's values, which ends when the vendor's ``Vendor/changes``
    ///   end.
    /// - Throws: Whatever the vendor's ``Vendor/changes`` throw. Cancelling the iterating task
    ///   ends the sequence, or throws `CancellationError` from it.
    /// - Complexity: One resolve per change the vendor reports for `flag`'s key.
    public func values<Value: Equatable>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> some AsyncSequence<Value, any Error> {
        // Afluent has no operator to put one sequence after another or to drop repeats, so `chain`
        // and `removeDuplicates` come from swift-async-algorithms.
        Deferred {
            // Listen before resolving the current value, so a change made in between is heard.
            let changes = AsyncIteratorSequence(vendor.changes.makeAsyncIterator())
            return chain(
                Just(value(of: flag, in: context)),
                changes
                    .filter { $0 == flag.key }
                    .map { _ in value(of: flag, in: context) }
            )
        }
        .removeDuplicates { previous, next in previous == next }
    }
}
