// Each test is self-contained; see FlagClientTests.swift.

import ExperimentationServiceTestSupport
import FeatureFlags
import PropertyBased
import Testing

@Suite("CircuitBreaker.State")
struct CircuitBreakerStateTests {
    @Test("A reset breaker's sources are the empty set")
    func resetHasNoSources() {
        let sut = CircuitBreaker.State.reset
        let expected = Set<CircuitBreaker.Source>()

        let actual = sut.sources

        #expect(actual == expected)
    }

    @Test("A breaker tripped by one source has that source alone")
    func oneSource() {
        let sut = CircuitBreaker.State.tripped([.healthCheck])
        let expected: Set<CircuitBreaker.Source> = [.healthCheck]

        let actual = sut.sources

        #expect(actual == expected)
    }

    @Test("A breaker tripped by every source has them all")
    func everySource() {
        let sut = CircuitBreaker.State.tripped(Set(CircuitBreaker.Source.allCases))
        let expected: Set<CircuitBreaker.Source> = [.code, .override, .vendor, .healthCheck]

        let actual = sut.sources

        #expect(actual == expected)
    }

    @Test("A client's state of a breaker tripped by code and an override has both sources")
    func clientState() {
        let payments = CircuitBreaker("payments")
        let sut = FlagClient(vendor: StaticVendor([:]))
        sut.trip(payments)
        sut.trip(payments, by: .override)
        let expected: Set<CircuitBreaker.Source> = [.code, .override]

        let actual = sut.state(of: payments).sources

        #expect(actual == expected)
    }

    @Test(
        "The sources are the set a state was tripped with, and none for reset",
        .tags(.randomized)
    )
    func matchesTheCase() async {
        let anySource = Gen.element(of: CircuitBreaker.Source.allCases).map { $0! }
        await propertyCheck(count: 100, input: anySource.set(ofAtMost: 0 ... 4)) { sources in
            // Naive: reset when no source tripped it, else exactly the sources it was tripped with.
            let sut: CircuitBreaker.State = sources.isEmpty ? .reset : .tripped(sources)
            let expected = sources

            let actual = sut.sources

            #expect(actual == expected)
        }
    }
}
