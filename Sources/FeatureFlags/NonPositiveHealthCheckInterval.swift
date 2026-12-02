/// A health check interval of zero or less, which
/// ``FlagClient/monitor(_:every:clock:healthCheck:)`` refuses rather than run checks without pause.
public struct NonPositiveHealthCheckInterval: Error, Hashable, Sendable {
    /// The error for a health check interval of zero or less.
    public init() {}
}
