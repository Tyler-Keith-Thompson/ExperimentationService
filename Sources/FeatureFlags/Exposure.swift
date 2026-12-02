/// One read of a flag's value or an experiment's variant by app code: the value it got, why it
/// had that value, and the subject it was read for.
///
/// A ``FlagClient`` given an ``ExposureReporter`` reports one for each value app code reads:
/// each call of ``FlagClient/value(of:in:)``, ``FlagClient/lock(_:in:)``,
/// ``FlagClient/assignment(of:in:)`` and ``FlagClient/variant(of:in:)``, and each element
/// ``FlagClient/values(of:in:)`` and ``FlagClient/variants(of:in:)`` emit.
/// ``FlagClient/evaluation(of:in:)`` reports none: it is how tools inspect a flag without
/// exposing anyone to it.
public struct Exposure: Hashable, Sendable {
    /// What was read: a feature flag, or an experiment's variant.
    public enum Kind: Hashable, Sendable {
        /// A ``FeatureFlag``'s value.
        case flag
        /// An ``Experiment``'s variant.
        case experiment
    }

    /// The key of the flag or experiment that was read.
    public let key: String
    /// The value app code got, as a vendor would answer with it (``FlagValueConvertible/flagValue``),
    /// or ``FlagValue/null`` when no ``FlagValue`` holds it.
    public let value: FlagValue
    /// Why the flag or experiment had ``value``.
    public let reason: FlagEvaluation<FlagValue>.Reason
    /// Whether a flag or an experiment was read.
    public let kind: Kind
    /// The targeting key of the context it was read for, or `nil` for an anonymous subject.
    public let targetingKey: String?

    /// An exposure of the flag or experiment `key` to the subject `targetingKey`, which got
    /// `value` for `reason`.
    ///
    /// - Parameters:
    ///   - key: The key of the flag or experiment that was read.
    ///   - value: The value app code got.
    ///   - reason: Why the flag or experiment had `value`.
    ///   - kind: Whether a flag or an experiment was read.
    ///   - targetingKey: The targeting key of the context it was read for, or `nil` for an
    ///     anonymous subject.
    public init(
        key: String,
        value: FlagValue,
        reason: FlagEvaluation<FlagValue>.Reason,
        kind: Kind,
        targetingKey: String?
    ) {
        self.key = key
        self.value = value
        self.reason = reason
        self.kind = kind
        self.targetingKey = targetingKey
    }
}

extension Exposure {
    /// The exposure of the flag or experiment `key`, read as `kind` for `context`, to
    /// `evaluation`.
    init<Value>(key: String, evaluation: FlagEvaluation<Value>, kind: Kind, context: EvaluationContext) {
        // A value no FlagValue holds is still a read: reporting it as null keeps the count of
        // exposures right, where dropping it would hide that the subject saw the flag.
        self.init(
            key: key,
            value: (try? evaluation.value.flagValue) ?? .null,
            reason: evaluation.reason.ofFlagValue,
            kind: kind,
            targetingKey: context.targetingKey
        )
    }
}

extension FlagEvaluation.Reason {
    /// The same reason, for a flag read as its ``FlagValue``.
    fileprivate var ofFlagValue: FlagEvaluation<FlagValue>.Reason {
        switch self {
        case .circuitBreaker: .circuitBreaker
        case .override: .override
        case .locked: .locked
        case .resolved(let vendor): .resolved(by: vendor)
        case .default: .default
        case .error(let code): .error(code.ofFlagValue)
        }
    }
}

extension FlagEvaluation.ErrorCode {
    /// The same code, for a flag read as its ``FlagValue``.
    fileprivate var ofFlagValue: FlagEvaluation<FlagValue>.ErrorCode {
        switch self {
        case .vendorNotReady: .vendorNotReady
        case .vendorFailure: .vendorFailure
        case .typeMismatch: .typeMismatch
        }
    }
}
