public import EventMacros
public import FeatureFlags

/// App code read a flag's value or an experiment's variant: the Traffluent event a
/// ``TrackerExposureReporter`` tracks for each ``/FeatureFlags/Exposure`` it sends.
///
/// The value is the ``/FeatureFlags/FlagValue`` the app got, written as the JSON it reads as, so a
/// tracking plan accepts any value there. The reason is split in three: ``reason``, with the
/// vendor that answered in ``vendor`` and the failure in ``errorCode`` where the reason has one.
/// The targeting key identifies a person across sessions, so it is `Sensitive`, and the event is
/// collected for a consent category of its own, `experiments` (``consentCategory``), rather than
/// `analytics`: a tracker given a consent tracks it only once the app grants that category, and a
/// destination that redacts sensitive values leaves the key out.
@Event(name: "flag_exposed", consent: ConsentCategory("experiments"))
public struct FlagExposed {
    /// Why the flag or experiment had its value.
    public enum Reason: String, Codable, Sendable {
        /// A tripped circuit breaker gave it its off value.
        case circuitBreaker = "circuit_breaker"
        /// An override gave it its value.
        case override
        /// It kept the value it was locked at.
        case locked
        /// A vendor answered; ``FlagExposed/vendor`` names it.
        case resolved
        /// No vendor answered, so it had its default value.
        case `default`
        /// A vendor failed, so it had its default value; ``FlagExposed/errorCode`` says how.
        case error
    }

    /// How a vendor failed, when the reason is ``Reason/error``.
    public enum ErrorCode: String, Codable, Sendable {
        /// A vendor had no values yet.
        case vendorNotReady = "vendor_not_ready"
        /// A vendor's service was unreachable or answered with something it couldn't read.
        case vendorFailure = "vendor_failure"
        /// A vendor answered with a value the flag's type can't hold.
        case typeMismatch = "type_mismatch"
    }

    /// What was read.
    public enum Kind: String, Codable, Sendable {
        /// A feature flag's value.
        case flag
        /// An experiment's variant.
        case experiment
    }

    /// The key of the flag or experiment that was read.
    public var key: String
    /// The value the app got.
    public var value: FlagValue
    /// Why the flag or experiment had ``value``.
    public var reason: Reason
    /// The vendor that answered, when the reason is ``Reason/resolved``.
    public var vendor: String?
    /// How the first failing vendor failed, when the reason is ``Reason/error``.
    public var errorCode: ErrorCode?
    /// Whether a flag or an experiment was read.
    public var kind: Kind
    /// The targeting key of the subject it was read for, or `nil` for an anonymous one.
    public var targetingKey: Sensitive<String>?

    /// The event for `exposure`.
    ///
    /// - Parameter exposure: The read to track.
    public init(_ exposure: Exposure) {
        key = exposure.key
        value = exposure.value
        reason = Reason(exposure.reason)
        vendor = exposure.reason.vendor
        errorCode = exposure.reason.errorCode.map(ErrorCode.init)
        kind = Kind(exposure.kind)
        targetingKey = exposure.targetingKey.map(Sensitive.init)
    }
}

extension FlagExposed.Reason {
    fileprivate init(_ reason: FlagEvaluation<FlagValue>.Reason) {
        switch reason {
        case .circuitBreaker: self = .circuitBreaker
        case .override: self = .override
        case .locked: self = .locked
        case .resolved: self = .resolved
        case .default: self = .default
        case .error: self = .error
        }
    }
}

extension FlagExposed.ErrorCode {
    fileprivate init(_ code: FlagEvaluation<FlagValue>.ErrorCode) {
        switch code {
        case .vendorNotReady: self = .vendorNotReady
        case .vendorFailure: self = .vendorFailure
        case .typeMismatch: self = .typeMismatch
        }
    }
}

extension FlagExposed.Kind {
    fileprivate init(_ kind: Exposure.Kind) {
        switch kind {
        case .flag: self = .flag
        case .experiment: self = .experiment
        }
    }
}

extension FlagEvaluation<FlagValue>.Reason {
    /// The vendor that answered, for ``resolved(by:)``.
    fileprivate var vendor: String? {
        if case .resolved(let vendor) = self { return vendor }
        return nil
    }

    /// The failure, for ``error(_:)``.
    fileprivate var errorCode: FlagEvaluation<FlagValue>.ErrorCode? {
        if case .error(let code) = self { return code }
        return nil
    }
}
