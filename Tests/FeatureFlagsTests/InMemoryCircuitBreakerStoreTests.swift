// Each test is self-contained; see FlagClientTests.swift. No test sleeps: each makes its iterator
// over `changes`, which subscribes it, before changing the store.

import FeatureFlags
import Testing

@Suite("InMemoryCircuitBreakerStore", .timeLimit(.minutes(1)))
struct InMemoryCircuitBreakerStoreTests {
    @Test("A new store holds the breakers it is given tripped, and every other one reset")
    func initialStates() {
        let sut = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("payments")])
        let expected = CircuitBreaker.State.tripped
        let expectedOther = CircuitBreaker.State.reset

        let actual = sut.state(of: CircuitBreaker("payments"))

        #expect(actual == expected)
        #expect(sut.state(of: CircuitBreaker("search")) == expectedOther)
    }

    @Test("A store made without breakers holds every breaker reset")
    func resetByDefault() {
        let sut = InMemoryCircuitBreakerStore()
        let expected = CircuitBreaker.State.reset

        let actual = sut.state(of: CircuitBreaker("payments"))

        #expect(actual == expected)
    }

    @Test("Tripping a breaker holds it tripped, and resetting it holds it reset")
    func updateState() {
        let payments = CircuitBreaker("payments")
        let sut = InMemoryCircuitBreakerStore()
        let expected: [CircuitBreaker.State] = [.tripped, .reset]

        sut.updateState(.tripped, of: payments)
        let actualTripped = sut.state(of: payments)
        sut.updateState(.reset, of: payments)
        let actualReset = sut.state(of: payments)

        #expect([actualTripped, actualReset] == expected)
    }

    @Test("Resetting one breaker leaves the others tripped")
    func resetOne() {
        let sut = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("payments"), CircuitBreaker("search")])
        let expected = CircuitBreaker.State.tripped
        let expectedReset = CircuitBreaker.State.reset

        sut.updateState(.reset, of: CircuitBreaker("payments"))
        let actual = sut.state(of: CircuitBreaker("search"))

        #expect(sut.state(of: CircuitBreaker("payments")) == expectedReset)
        #expect(actual == expected)
    }

    @Test("Every change of state reports the breaker's name through changes, in order")
    func changesReportNames() async throws {
        let sut = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("search")])
        let expected: [String?] = ["payments", "search", "payments"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.updateState(.tripped, of: CircuitBreaker("payments"))
        sut.updateState(.reset, of: CircuitBreaker("search"))
        sut.updateState(.reset, of: CircuitBreaker("payments"))
        let actual = [try await iterator.next(), try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("Putting a breaker in the state it is already in reports nothing")
    func sameStateReportsNothing() async throws {
        let sut = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("search")])
        let expected: [String?] = ["payments", "limits"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.updateState(.tripped, of: CircuitBreaker("payments"))
        sut.updateState(.tripped, of: CircuitBreaker("payments"))
        sut.updateState(.tripped, of: CircuitBreaker("search"))
        sut.updateState(.reset, of: CircuitBreaker("checkout"))
        sut.updateState(.tripped, of: CircuitBreaker("limits"))
        let actual = [try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }
}
