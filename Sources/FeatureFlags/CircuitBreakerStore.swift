import Afluent
import Mockable

/// The state of each ``CircuitBreaker``, by name.
///
/// A ``FlagClient`` asks its store before anything else for the breakers that guard a flag, and
/// a flag one of them shuts off has its off value for reason
/// ``FlagEvaluation/Reason/circuitBreaker``. ``InMemoryCircuitBreakerStore`` keeps its states for
/// the life of the process; conform a type of your own to keep them across launches.
@Mockable
public protocol CircuitBreakerStore: Sendable {
    /// The names of breakers whose state was updated, each as it changes.
    ///
    /// An iterator hears the changes made from its creation on. The sequence ends when the
    /// store's states stop changing.
    var changes: AnyAsyncSequence<String> { get }

    /// The state of `breaker`: ``CircuitBreaker/State/reset`` when the store doesn't know it.
    ///
    /// - Parameter breaker: The breaker.
    /// - Returns: The breaker's state.
    func state(of breaker: CircuitBreaker) -> CircuitBreaker.State

    /// Puts `breaker` in `state` from now on, and reports its name through ``changes``.
    ///
    /// - Parameters:
    ///   - state: The breaker's state.
    ///   - breaker: The breaker.
    func updateState(_ state: CircuitBreaker.State, of breaker: CircuitBreaker)
}
