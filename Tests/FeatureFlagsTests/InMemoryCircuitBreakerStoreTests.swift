// Each test is self-contained; see FlagClientTests.swift. No test sleeps: each makes its iterator
// over `changes`, which subscribes it, before changing the store.

import ExperimentationServiceTestSupport
import FeatureFlags
import PropertyBased
import Testing

@Suite("InMemoryCircuitBreakerStore", .timeLimit(.minutes(1)))
struct InMemoryCircuitBreakerStoreTests {
    @Test("A new store holds the breakers it is given tripped by code, and every other one reset")
    func initialStates() {
        let sut = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("payments")])
        let expected = CircuitBreaker.State.tripped([.code])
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

    @Test("Tripping a breaker by a source holds it tripped by that source, and resetting that source holds it reset")
    func tripAndReset() {
        let payments = CircuitBreaker("payments")
        let sut = InMemoryCircuitBreakerStore()
        let expected: [CircuitBreaker.State] = [.tripped([.healthCheck]), .reset]

        sut.trip(payments, by: .healthCheck)
        let actualTripped = sut.state(of: payments)
        sut.reset(payments, by: .healthCheck)
        let actualReset = sut.state(of: payments)

        #expect([actualTripped, actualReset] == expected)
    }

    @Test("Every source a breaker is tripped by is held, and a reset by one leaves the others")
    func sourcesKeptApart() {
        let payments = CircuitBreaker("payments")
        let sut = InMemoryCircuitBreakerStore()
        let expectedAll = CircuitBreaker.State.tripped(Set(CircuitBreaker.Source.allCases))
        let expectedRest = CircuitBreaker.State.tripped([.code, .vendor])

        for source in CircuitBreaker.Source.allCases {
            sut.trip(payments, by: source)
        }
        let actualAll = sut.state(of: payments)
        sut.reset(payments, by: .override)
        sut.reset(payments, by: .healthCheck)
        let actualRest = sut.state(of: payments)

        #expect(actualAll == expectedAll)
        #expect(actualRest == expectedRest)
    }

    @Test("A reset by a source that didn't trip the breaker leaves its trip in place")
    func resetByOtherSourceKeepsTrip() {
        let payments = CircuitBreaker("payments")
        let sut = InMemoryCircuitBreakerStore(tripped: [payments])
        let expected = CircuitBreaker.State.tripped([.code])

        sut.reset(payments, by: .override)
        sut.reset(payments, by: .vendor)
        sut.reset(payments, by: .healthCheck)
        let actual = sut.state(of: payments)

        #expect(actual == expected)
    }

    @Test("Resetting one breaker leaves the others tripped")
    func resetOne() {
        let sut = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("payments"), CircuitBreaker("search")])
        let expected = CircuitBreaker.State.tripped([.code])
        let expectedReset = CircuitBreaker.State.reset

        sut.reset(CircuitBreaker("payments"), by: .code)
        let actual = sut.state(of: CircuitBreaker("search"))

        #expect(sut.state(of: CircuitBreaker("payments")) == expectedReset)
        #expect(actual == expected)
    }

    @Test("A breaker's state is kept under its name, whatever its vendor key")
    func keyedByName() {
        let sut = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("payments", vendorKey: "payments-kill")])
        let expected = CircuitBreaker.State.tripped([.code, .override])

        sut.trip(CircuitBreaker("payments", vendorKey: "other-kill"), by: .override)
        let actual = sut.state(of: CircuitBreaker("payments"))

        #expect(actual == expected)
    }

    @Test("Every change of state reports the breaker's name through changes, in order")
    func changesReportNames() async throws {
        let sut = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("search")])
        let expected: [String?] = ["payments", "search", "payments"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.trip(CircuitBreaker("payments"), by: .code)
        sut.reset(CircuitBreaker("search"), by: .code)
        sut.reset(CircuitBreaker("payments"), by: .code)
        let actual = [try await iterator.next(), try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("A trip or reset that changes a tripped breaker's sources reports its name")
    func sourceChangeReports() async throws {
        let sut = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("payments")])
        let expected: [String?] = ["payments", "payments"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.trip(CircuitBreaker("payments"), by: .healthCheck)
        sut.reset(CircuitBreaker("payments"), by: .healthCheck)
        let actual = [try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("A trip or reset that leaves a breaker's state as it was reports nothing")
    func sameStateReportsNothing() async throws {
        let sut = InMemoryCircuitBreakerStore(tripped: [CircuitBreaker("search")])
        let expected: [String?] = ["payments", "limits"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.trip(CircuitBreaker("payments"), by: .code)
        sut.trip(CircuitBreaker("payments"), by: .code)
        sut.trip(CircuitBreaker("search"), by: .code)
        sut.reset(CircuitBreaker("checkout"), by: .code)
        sut.reset(CircuitBreaker("search"), by: .override)
        sut.trip(CircuitBreaker("limits"), by: .override)
        let actual = [try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test(
        "After any trips and resets, a breaker is tripped by each source whose last update tripped it, and only changes report",
        .tags(.randomized)
    )
    func matchesLastUpdatePerSource() async {
        let breakerName = Gen.element(of: ["p", "q"]).map { $0! }
        let anySource = Gen.element(of: CircuitBreaker.Source.allCases).map { $0! }
        let update = zip(Gen.bool(), breakerName, anySource).array(of: 0 ... 12)
        let initiallyTripped = breakerName.set(ofAtMost: 0 ... 2)
        await propertyCheck(count: 300, input: initiallyTripped, update) { initiallyTripped, updates in
            let sut = InMemoryCircuitBreakerStore(tripped: Set(initiallyTripped.map { CircuitBreaker($0) }))
            // Naive: for each name and source, the last update wins, and an update reports when it
            // changes the set of sources whose last update tripped.
            var expectedReports = [String]()
            var lastTripped = Dictionary(uniqueKeysWithValues: initiallyTripped.map { ("\($0)/code", true) })
            func sources(of name: String) -> Set<CircuitBreaker.Source> {
                Set(CircuitBreaker.Source.allCases.filter { lastTripped["\(name)/\($0)"] == true })
            }
            for (isTrip, name, source) in updates {
                let before = sources(of: name)
                lastTripped["\(name)/\(source)"] = isTrip
                if sources(of: name) != before {
                    expectedReports.append(name)
                }
            }
            let expected = ["p", "q"].map { name in
                sources(of: name).isEmpty ? CircuitBreaker.State.reset : .tripped(sources(of: name))
            }
            var reports = sut.changes.makeAsyncIterator()

            for (isTrip, name, source) in updates {
                if isTrip {
                    sut.trip(CircuitBreaker(name), by: source)
                } else {
                    sut.reset(CircuitBreaker(name), by: source)
                }
            }
            sut.trip(CircuitBreaker("end"), by: .code)
            var actualReports = [String]()
            while let report = try? await reports.next(), report != "end" {
                actualReports.append(report)
            }
            let actual = ["p", "q"].map { sut.state(of: CircuitBreaker($0)) }

            #expect(actual == expected)
            #expect(actualReports == expectedReports)
        }
    }
}
