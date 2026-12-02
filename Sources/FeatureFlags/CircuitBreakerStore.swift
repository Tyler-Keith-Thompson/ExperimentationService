import Afluent
import Mockable

/// The sources that tripped each ``CircuitBreaker``, by name.
///
/// A ``FlagClient`` asks its store before anything else for the breakers that guard a flag, adds
/// the breaker's vendor flag (``CircuitBreaker/vendorKey``) to what the store holds, and a flag one
/// of them shuts off has its off value for reason ``FlagEvaluation/Reason/circuitBreaker``.
/// ``InMemoryCircuitBreakerStore`` keeps its states for the life of the process; conform a type of
/// your own to keep them across launches.
///
/// A store keeps each source's trip apart: a reset by one source leaves a trip by another in place.
@Mockable
public protocol CircuitBreakerStore: Sendable {
    /// The names of breakers whose state changed, each as it changes.
    ///
    /// An iterator hears the changes made from its creation on. The sequence ends when the
    /// store's states stop changing.
    var changes: AnyAsyncSequence<String> { get }

    /// The state of `breaker` as the store holds it: ``CircuitBreaker/State/reset`` when no source
    /// has it tripped, as for a breaker the store doesn't know.
    ///
    /// - Parameter breaker: The breaker, known by its name.
    /// - Returns: The breaker's state, with every source the store holds tripping it.
    func state(of breaker: CircuitBreaker) -> CircuitBreaker.State

    /// Trips `breaker` by `source` from now on, and reports its name through ``changes`` when its
    /// state changes.
    ///
    /// - Parameters:
    ///   - breaker: The breaker, known by its name.
    ///   - source: What tripped it.
    func trip(_ breaker: CircuitBreaker, by source: CircuitBreaker.Source)

    /// Ends `source`'s trip of `breaker`, leaving any other source's in place, and reports its name
    /// through ``changes`` when its state changes.
    ///
    /// - Parameters:
    ///   - breaker: The breaker, known by its name.
    ///   - source: The source whose trip ends.
    func reset(_ breaker: CircuitBreaker, by source: CircuitBreaker.Source)
}
