/// A flag's value and why it has it.
public struct FlagEvaluation<Value: FlagValueConvertible>: Sendable {
    /// Why a flag has the value it does.
    public enum Reason: Hashable, Sendable {
        /// A ``CircuitBreaker`` guarding the flag was tripped, so the flag has the off value it
        /// was guarded with, and neither its override, its lock nor the vendor was asked.
        case circuitBreaker
        /// The client's ``OverrideStore`` held an override of the flag's type, so the vendor
        /// wasn't asked.
        case override
        /// The client's ``LockStore`` held the value the flag was locked at when a feature
        /// started (``FlagClient/lock(_:in:)``), so the vendor wasn't asked.
        case locked
        /// The vendor answered.
        case resolved
        /// The vendor had no answer, so the flag has its default value.
        case `default`
        /// Resolving failed, so the flag has its default value.
        case error(ErrorCode)
    }

    /// What failed when an evaluation's reason is ``Reason/error(_:)``.
    public enum ErrorCode: Hashable, Sendable {
        /// The vendor threw ``VendorError``.
        case vendorFailure
        /// The vendor answered with a value the flag's type can't hold.
        case typeMismatch
    }

    /// The flag's value.
    public let value: Value
    /// Why the flag has ``value``.
    public let reason: Reason

    /// An evaluation giving a flag `value`, for `reason`.
    ///
    /// - Parameters:
    ///   - value: The flag's value.
    ///   - reason: Why the flag has `value`.
    public init(value: Value, reason: Reason) {
        self.value = value
        self.reason = reason
    }
}

extension FlagEvaluation: Equatable where Value: Equatable {}
extension FlagEvaluation: Hashable where Value: Hashable {}
