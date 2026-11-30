/// A named switch whose only job is to shut a feature off while it misbehaves.
///
/// A flag guarded by a breaker (``FeatureFlag/guarded(by:whenTripped:)``) has the off value it
/// was guarded with while the breaker is tripped, whatever its override, its lock or the vendor
/// says, for reason ``FlagEvaluation/Reason/circuitBreaker``. ``FlagClient/trip(_:)`` shuts it
/// off and ``FlagClient/reset(_:)`` lets the flag resolve as before.
///
/// ```swift
/// let payments = CircuitBreaker("payments")
/// let newCheckout = FeatureFlag("new-checkout", default: false)
///     .guarded(by: payments, whenTripped: false)
/// client.trip(payments)
/// client.value(of: newCheckout)  // false
/// ```
public struct CircuitBreaker: Hashable, Sendable {
    /// Whether a breaker shuts off what it guards.
    public enum State: Hashable, Sendable {
        /// The breaker lets the flags it guards resolve as usual.
        case reset
        /// The breaker shuts off what it guards: each flag has the off value it was guarded with.
        case tripped
    }

    /// The name the breaker's state is kept under in a ``CircuitBreakerStore``.
    public let name: String

    /// A breaker known as `name`.
    ///
    /// - Parameter name: The name the breaker's state is kept under.
    public init(_ name: String) {
        self.name = name
    }
}
