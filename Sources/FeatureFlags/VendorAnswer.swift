/// What one vendor's answer is to a flag of type `Value`.
enum VendorAnswer<Value: FlagValueConvertible> {
    /// An answer the flag's type holds.
    case usable(Value)
    /// No answer.
    case missing
    /// A failure, which passes the flag to the next vendor.
    case failed(FlagEvaluation<Value>.ErrorCode)
}

extension Vendor {
    /// The vendor's answer for `flag` in `context`, as `flag`'s type holds it.
    func answer<Value>(for flag: FeatureFlag<Value>, in context: EvaluationContext) -> VendorAnswer<Value> {
        let answer: FlagValue?
        do {
            answer = try resolve(flag.key, in: context)
        } catch {
            switch error {
            case .notReady: return .failed(.vendorNotReady)
            case .failed: return .failed(.vendorFailure)
            }
        }
        guard let answer else {
            return .missing
        }
        do {
            return .usable(try Value(flagValue: answer))
        } catch {
            return .failed(.typeMismatch)
        }
    }
}
