// The samples of the Circuit breakers article (ExperimentationService.docc/CircuitBreakers.md),
// copied verbatim, so the article cannot drift from the code. A line the article follows with a
// `// value` comment is wrapped in an assertion of that value.

import ExperimentationService
import Testing

@Suite("Circuit breakers article", .timeLimit(.minutes(1)))
struct CircuitBreakersArticleTests {
    @Test("Tripping a breaker shuts off every flag it guards, and resetting it gives them their values back")
    func tripAndReset() {
        let payments = CircuitBreaker("payments")
        let newCheckout = FeatureFlag("new-checkout", default: false)
            .guarded(by: payments, whenTripped: false)
        let applePay = FeatureFlag("apple-pay", default: false)
            .guarded(by: payments, whenTripped: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true), "apple-pay": .bool(true)]))
        let expectedOff = false
        let expectedState = CircuitBreaker.State.tripped
        let expectedReset = true

        client.trip(payments)
        let actualNewCheckout = client.value(of: newCheckout)
        let actualApplePay = client.value(of: applePay)
        let actualState = client.state(of: payments)

        client.reset(payments)
        let actualReset = client.value(of: newCheckout)

        #expect(actualNewCheckout == expectedOff)
        #expect(actualApplePay == expectedOff)
        #expect(actualState == expectedState)
        #expect(actualReset == expectedReset)
    }

    @Test("A breaker's stream gives its state, then its state after it trips")
    func watchABreaker() async throws {
        let payments = CircuitBreaker("payments")
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true), "apple-pay": .bool(true)]))
        let expectedInitial: CircuitBreaker.State? = .reset
        let expectedTripped: CircuitBreaker.State? = .tripped

        var states = client.states(of: payments).makeAsyncIterator()
        let actualInitial = try await states.next()
        client.trip(payments)
        let actualTripped = try await states.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualTripped == expectedTripped)
    }

    @Test("A client given a store with a breaker tripped gives the flags it guards their off value")
    func startTripped() {
        let payments = CircuitBreaker("payments")
        let newCheckout = FeatureFlag("new-checkout", default: false)
            .guarded(by: payments, whenTripped: false)
        let expected = false

        let breakers = InMemoryCircuitBreakerStore(tripped: [payments])
        let guarded = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]), breakers: breakers)
        let actual = guarded.value(of: newCheckout)

        #expect(actual == expected)
    }
}
