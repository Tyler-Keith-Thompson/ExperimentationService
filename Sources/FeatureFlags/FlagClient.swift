/// The one API app code asks for a flag's value, whichever vendor answers behind it.
///
/// A flag the vendor has no answer for, or fails to resolve, has its default value, so evaluating
/// never fails.
///
/// ```swift
/// let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
/// client.value(of: FeatureFlag("new-checkout", default: false))  // true
/// ```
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
}
