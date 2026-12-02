import Afluent
import Synchronization

// A class rather than a struct over shared storage: a struct's copies would share their updates,
// which no reader of a value type expects. The sources sit behind a Mutex because a client reads
// them from the synchronous `evaluation(of:in:)`, so an actor's hops would make it async; switch to
// an actor if an update ever has to await. They are keyed by name, as a breaker's vendor key is the
// client's business, not the store's. The names go out through a PassthroughSubject, which fans
// each one out to every listener subscribed at the time. Unlike the override and lock stores, it
// reports a name only when the state changes: several failure detectors tripping one breaker
// shouldn't wake every listener of the flags it guards each time.

/// A circuit breaker store that keeps its states in memory, for the life of the process: the
/// store a ``FlagClient`` has unless it is given another.
///
/// ```swift
/// let breakers = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("payments")])
/// breakers.trip(CircuitBreaker("payments"), by: .healthCheck)
/// breakers.reset(CircuitBreaker("payments"), by: .code)
/// breakers.state(of: CircuitBreaker("payments"))  // .tripped([.healthCheck])
/// ```
///
/// Its states change in place, and every holder of the store sees the change, so it is a class.
/// Its ``changes`` never end.
public final class InMemoryCircuitBreakerStore: CircuitBreakerStore {
    private let storage: Mutex<[String: Set<CircuitBreaker.Source>]>
    private let changedNames = PassthroughSubject<String>()

    /// The name of each breaker whose state changes, from when an iterator is made.
    public var changes: AnyAsyncSequence<String> {
        changedNames.eraseToAnyAsyncSequence()
    }

    /// A store in which `tripped` are tripped by ``CircuitBreaker/Source/code`` and every other
    /// breaker is reset.
    ///
    /// - Parameter tripped: The breakers that start tripped.
    public init(tripped: Set<CircuitBreaker> = []) {
        storage = Mutex(Dictionary(tripped.map { ($0.name, [.code]) }, uniquingKeysWith: { first, _ in first }))
    }

    /// The state of `breaker`: tripped by the sources the store holds for its name, or
    /// ``CircuitBreaker/State/reset`` when it holds none.
    ///
    /// - Complexity: O(1) on average.
    public func state(of breaker: CircuitBreaker) -> CircuitBreaker.State {
        CircuitBreaker.State(sources: storage.withLock { $0[breaker.name] ?? [] })
    }

    /// Trips `breaker` by `source`, and reports its name through ``changes`` unless `source` had
    /// it tripped already.
    ///
    /// - Parameters:
    ///   - breaker: The breaker, known by its name.
    ///   - source: What tripped it.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    public func trip(_ breaker: CircuitBreaker, by source: CircuitBreaker.Source) {
        let changed = storage.withLock { $0[breaker.name, default: []].insert(source).inserted }
        if changed {
            changedNames.send(breaker.name)
        }
    }

    /// Ends `source`'s trip of `breaker`, leaving any other source's in place, and reports its name
    /// through ``changes`` when `source` had it tripped.
    ///
    /// - Parameters:
    ///   - breaker: The breaker, known by its name.
    ///   - source: The source whose trip ends.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    public func reset(_ breaker: CircuitBreaker, by source: CircuitBreaker.Source) {
        let changed = storage.withLock { $0[breaker.name]?.remove(source) != nil }
        if changed {
            changedNames.send(breaker.name)
        }
    }
}
