/// A flag's value and why it has it.
public struct FlagEvaluation<Value: FlagValueConvertible>: Sendable {
    /// Why a flag has the value it does.
    public enum Reason: Hashable, Sendable {
        /// A ``CircuitBreaker`` guarding the flag was tripped, so the flag has the off value it
        /// was guarded with, and neither its override, its lock nor any vendor was asked.
        case circuitBreaker
        /// The client's ``OverrideStore`` held an override of the flag's type, so no vendor was
        /// asked.
        case override
        /// The client's ``LockStore`` held the value the flag was locked at when a feature
        /// started (``FlagClient/lock(_:in:)``), so no vendor was asked.
        case locked
        /// A vendor answered with a value of the flag's type: the first of the client's
        /// ``FlagClient/vendors`` to do so, named by its ``Vendor/name``.
        case resolved(by: String)
        /// No vendor had an answer, so the flag has its default value.
        case `default`
        /// No vendor answered with a value of the flag's type and at least one failed, so the flag
        /// has its default value. The code is the first failure in vendor order, so a vendor that
        /// isn't ready ahead of one that failed gives ``ErrorCode/vendorNotReady``, and one that
        /// failed ahead of one that isn't ready gives ``ErrorCode/vendorFailure``.
        case error(ErrorCode)
    }

    /// What failed when an evaluation's reason is ``Reason/error(_:)``.
    public enum ErrorCode: Hashable, Sendable {
        /// A vendor threw ``VendorError/notReady``: it has no values yet.
        case vendorNotReady
        /// A vendor threw ``VendorError/failed``: its service is unreachable or answered with
        /// something it can't read.
        case vendorFailure
        /// A vendor answered with a value the flag's type can't hold.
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
