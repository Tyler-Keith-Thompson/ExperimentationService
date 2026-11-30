import Afluent
import Synchronization

// A class rather than a struct over shared storage: a struct's copies would share their updates,
// which no reader of a value type expects. The tripped breakers sit behind a Mutex because a
// client reads them from the synchronous `evaluation(of:in:)`, so an actor's hops would make it
// async; switch to an actor if an update ever has to await. The names go out through a
// PassthroughSubject, which fans each one out to every listener subscribed at the time. Unlike
// the override and lock stores, it reports a name only when the state changes: a breaker has two
// states, and several failure detectors tripping one breaker shouldn't wake every listener of the
// flags it guards each time.

/// A circuit breaker store that keeps its states in memory, for the life of the process: the
/// store a ``FlagClient`` has unless it is given another.
///
/// ```swift
/// let breakers = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("payments")])
/// breakers.updateState(.reset, of: CircuitBreaker("payments"))
/// ```
///
/// Its states change in place, and every holder of the store sees the change, so it is a class.
/// Its ``changes`` never end.
public final class InMemoryCircuitBreakerStore: CircuitBreakerStore {
    private let storage: Mutex<Set<CircuitBreaker>>
    private let changedNames = PassthroughSubject<String>()

    /// The name of each breaker whose state changes, from when an iterator is made.
    public var changes: AnyAsyncSequence<String> {
        changedNames.eraseToAnyAsyncSequence()
    }

    /// A store in which `tripped` are tripped and every other breaker is reset.
    ///
    /// - Parameter tripped: The breakers that start tripped.
    public init(tripped: Set<CircuitBreaker> = []) {
        storage = Mutex(tripped)
    }

    /// The state of `breaker`: ``CircuitBreaker/State/reset`` unless the store holds it tripped.
    ///
    /// - Complexity: O(1) on average.
    public func state(of breaker: CircuitBreaker) -> CircuitBreaker.State {
        storage.withLock { $0.contains(breaker) } ? .tripped : .reset
    }

    /// Puts `breaker` in `state` from now on, and reports its name through ``changes`` when its
    /// state was another; a breaker already in `state` reports nothing.
    ///
    /// - Parameters:
    ///   - state: The breaker's state.
    ///   - breaker: The breaker.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    public func updateState(_ state: CircuitBreaker.State, of breaker: CircuitBreaker) {
        let changed = storage.withLock { tripped in
            switch state {
            case .tripped: tripped.insert(breaker).inserted
            case .reset: tripped.remove(breaker) != nil
            }
        }
        if changed {
            changedNames.send(breaker.name)
        }
    }
}
