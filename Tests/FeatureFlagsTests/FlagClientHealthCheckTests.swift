// Each test is self-contained; see FlagClientTests.swift. The monitoring runs in a task the test
// cancels and awaits, and its checks are scheduled on a TestClock the test advances.
//
// No test sleeps. A test learns that a check ran from what the check itself sends (an AsyncStream
// of call numbers) or from the breaker's state stream. Before advancing the clock it waits, through
// AfluentTesting's wait(until:timeout:) on the real clock, for the monitoring to sleep until its
// next check: TestClock's checkSuspension throws once a sleep is pending. Advancing before that
// would start the wait from the advanced time.

import Afluent
import AfluentTesting
import Clocks
import FeatureFlags
import Mockable
import Synchronization
import Testing

@Suite("FlagClient: health checks", .timeLimit(.minutes(1)))
struct FlagClientHealthCheckTests {
    @Test("A failing health check trips the breaker by healthCheck, and a later passing one resets it")
    func failingThenPassing() async throws {
        struct Unhealthy: Error {}
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let clock = TestClock()
        let outcomes = Mutex([false, true])
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expected: [CircuitBreaker.State?] = [.reset, .tripped([.healthCheck]), .reset]
        let expectedOff = FlagEvaluation(value: false, reason: .circuitBreaker)
        var states = sut.states(of: payments).makeAsyncIterator()

        let actualInitial = try await states.next()
        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                let isHealthy = outcomes.withLock { $0.isEmpty ? true : $0.removeFirst() }
                if !isHealthy {
                    throw Unhealthy()
                }
            }
        }
        let actualTripped = try await states.next()
        let actualOff = sut.evaluation(of: flag)
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        await clock.advance(by: .seconds(30))
        let actualReset = try await states.next()
        monitoring.cancel()
        _ = await monitoring.result

        #expect([actualInitial, actualTripped, actualReset] == expected)
        #expect(actualOff == expectedOff)
    }

    @Test("A trip from code survives a passing health check, which resets only its own trip")
    func codeTripSurvivesPassingCheck() async throws {
        struct Unhealthy: Error {}
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let clock = TestClock()
        let outcomes = Mutex([false, true])
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        sut.trip(payments)
        let expected: [CircuitBreaker.State?] = [.tripped([.code]), .tripped([.code, .healthCheck]), .tripped([.code])]
        let expectedOff = FlagEvaluation(value: false, reason: .circuitBreaker)
        var states = sut.states(of: payments).makeAsyncIterator()

        let actualInitial = try await states.next()
        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                let isHealthy = outcomes.withLock { $0.isEmpty ? true : $0.removeFirst() }
                if !isHealthy {
                    throw Unhealthy()
                }
            }
        }
        let actualBoth = try await states.next()
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        await clock.advance(by: .seconds(30))
        let actualCode = try await states.next()
        let actualOff = sut.evaluation(of: flag)
        monitoring.cancel()
        _ = await monitoring.result

        #expect([actualInitial, actualBoth, actualCode] == expected)
        #expect(actualOff == expectedOff)
    }

    @Test("A passing health check leaves a breaker tripped by code tripped")
    func passingCheckLeavesCodeTrip() async throws {
        let payments = CircuitBreaker("payments")
        let clock = TestClock()
        let sut = FlagClient(vendor: StaticVendor([:]))
        sut.trip(payments)
        let expected = CircuitBreaker.State.tripped([.code])
        let (calls, continuation) = AsyncStream.makeStream(of: Int.self)
        let count = Mutex(0)
        var callNumbers = calls.makeAsyncIterator()

        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                continuation.yield(count.withLock { $0 += 1; return $0 })
            }
        }
        _ = await callNumbers.next()
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        let actual = sut.state(of: payments)
        monitoring.cancel()
        _ = await monitoring.result

        #expect(actual == expected)
    }

    @Test("The first check runs at once, and the next only once the interval has passed")
    func checksOncePerInterval() async throws {
        let payments = CircuitBreaker("payments")
        let clock = TestClock()
        let sut = FlagClient(vendor: StaticVendor([:]))
        let (calls, continuation) = AsyncStream.makeStream(of: Int.self)
        let count = Mutex(0)
        var callNumbers = calls.makeAsyncIterator()
        let expectedFirst: Int? = 1
        let expectedBeforeInterval = 1
        let expectedSecond: Int? = 2
        let expectedThird: Int? = 3

        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                continuation.yield(count.withLock { $0 += 1; return $0 })
            }
        }
        let actualFirst = await callNumbers.next()
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        await clock.advance(by: .seconds(29))
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        let actualBeforeInterval = count.withLock { $0 }
        await clock.advance(by: .seconds(1))
        let actualSecond = await callNumbers.next()
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        await clock.advance(by: .seconds(30))
        let actualThird = await callNumbers.next()
        monitoring.cancel()
        _ = await monitoring.result

        #expect(actualFirst == expectedFirst)
        #expect(actualBeforeInterval == expectedBeforeInterval)
        #expect(actualSecond == expectedSecond)
        #expect(actualThird == expectedThird)
    }

    @Test("A check that overruns the interval by three intervals is followed by one check, a full interval after it ends")
    func overrunningCheckDelaysTheNext() async throws {
        let payments = CircuitBreaker("payments")
        let clock = TestClock()
        let sut = FlagClient(vendor: StaticVendor([:]))
        let (calls, continuation) = AsyncStream.makeStream(of: Int.self)
        let count = Mutex(0)
        var callNumbers = calls.makeAsyncIterator()
        let expectedAfterOverrun = 1
        let expectedBeforeInterval = 1
        let expectedSecond: Int? = 2
        let expectedAfterSecond = 2

        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                let call = count.withLock { $0 += 1; return $0 }
                continuation.yield(call)
                if call == 1 {
                    try await clock.sleep(for: .seconds(120))
                }
            }
        }
        _ = await callNumbers.next()
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        await clock.advance(by: .seconds(120))
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        let actualAfterOverrun = count.withLock { $0 }
        await clock.advance(by: .seconds(29))
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        let actualBeforeInterval = count.withLock { $0 }
        await clock.advance(by: .seconds(1))
        let actualSecond = await callNumbers.next()
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        let actualAfterSecond = count.withLock { $0 }
        monitoring.cancel()
        _ = await monitoring.result

        #expect(actualAfterOverrun == expectedAfterOverrun)
        #expect(actualBeforeInterval == expectedBeforeInterval)
        #expect(actualSecond == expectedSecond)
        #expect(actualAfterSecond == expectedAfterSecond)
    }

    @Test("A trip from a failed check outlives the cancelled monitoring")
    func tripOutlivesCancellation() async throws {
        struct Unhealthy: Error {}
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let clock = TestClock()
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expected = CircuitBreaker.State.tripped([.healthCheck])
        let expectedOff = FlagEvaluation(value: false, reason: .circuitBreaker)
        var states = sut.states(of: payments).makeAsyncIterator()
        _ = try await states.next()

        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                throw Unhealthy()
            }
        }
        _ = try await states.next()
        monitoring.cancel()
        _ = await monitoring.result
        await clock.advance(by: .seconds(60))
        let actual = sut.state(of: payments)
        let actualOff = sut.evaluation(of: flag)

        #expect(actual == expected)
        #expect(actualOff == expectedOff)
    }

    @Test("Each check trips or resets the breaker named, and no other")
    func checksTheBreakerNamed() async throws {
        struct Unhealthy: Error {}
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let clock = TestClock()
        let sut = FlagClient(vendor: StaticVendor([:]))
        let expected: CircuitBreaker.State? = .tripped([.healthCheck])
        let expectedOther = CircuitBreaker.State.reset
        var states = sut.states(of: payments).makeAsyncIterator()
        _ = try await states.next()

        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                throw Unhealthy()
            }
        }
        let actual = try await states.next()
        let actualOther = sut.state(of: search)
        monitoring.cancel()
        _ = await monitoring.result

        #expect(actual == expected)
        #expect(actualOther == expectedOther)
    }

    @Test("Cancelling the monitoring while a check waits trips nothing, though the check throws CancellationError")
    func cancelledCheckTripsNothing() async throws {
        let payments = CircuitBreaker("payments")
        let clock = TestClock()
        let started = SingleValueSubject<Void>()
        let neverOpened = SingleValueSubject<Void>()
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .trip(.any, by: .any).willReturn()
            .reset(.any, by: .any).willReturn()
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: breakers)

        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                try? started.send()
                try await neverOpened.execute()
            }
        }
        try await started.execute()
        monitoring.cancel()
        let actual = await monitoring.result

        #expect(throws: Never.self) { try actual.get() }
        verify(breakers).trip(.any, by: .any).called(.never)
        verify(breakers).reset(.any, by: .any).called(.never)
    }

    @Test("A check that fails after the monitoring is cancelled trips nothing")
    func failureAfterCancellationTripsNothing() async throws {
        struct Unhealthy: Error {}
        let payments = CircuitBreaker("payments")
        let clock = TestClock()
        let started = SingleValueSubject<Void>()
        let neverOpened = SingleValueSubject<Void>()
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .trip(.any, by: .any).willReturn()
            .reset(.any, by: .any).willReturn()
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: breakers)

        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                try? started.send()
                _ = try? await neverOpened.execute()
                throw Unhealthy()
            }
        }
        try await started.execute()
        monitoring.cancel()
        _ = await monitoring.result

        verify(breakers).trip(.any, by: .any).called(.never)
    }

    @Test("A check that throws CancellationError while the monitoring isn't cancelled trips the breaker")
    func cancellationErrorWithoutCancellationTrips() async throws {
        let payments = CircuitBreaker("payments")
        let clock = TestClock()
        let sut = FlagClient(vendor: StaticVendor([:]))
        let expected: CircuitBreaker.State? = .tripped([.healthCheck])
        var states = sut.states(of: payments).makeAsyncIterator()
        _ = try await states.next()

        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                throw CancellationError()
            }
        }
        let actual = try await states.next()
        monitoring.cancel()
        _ = await monitoring.result

        #expect(actual == expected)
    }

    @Test("Cancelling the monitoring while it waits for the next check ends it without an error")
    func cancelWhileWaitingEnds() async throws {
        let payments = CircuitBreaker("payments")
        let clock = TestClock()
        let sut = FlagClient(vendor: StaticVendor([:]))
        let (calls, continuation) = AsyncStream.makeStream(of: Int.self)
        let count = Mutex(0)
        var callNumbers = calls.makeAsyncIterator()
        let expectedCalls = 1

        let monitoring = Task {
            try await sut.monitor(payments, every: .seconds(30), clock: clock) {
                continuation.yield(count.withLock { $0 += 1; return $0 })
            }
        }
        _ = await callNumbers.next()
        try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(2))
        monitoring.cancel()
        let actual = await monitoring.result
        await clock.advance(by: .seconds(60))

        let actualCalls = count.withLock { $0 }

        #expect(throws: Never.self) { try actual.get() }
        #expect(actualCalls == expectedCalls)
    }

    @Test(
        "An interval of zero or less throws NonPositiveHealthCheckInterval before any check",
        arguments: [Duration.zero, .nanoseconds(-1), .seconds(-30)]
    )
    func nonPositiveIntervalThrows(interval: Duration) async {
        let payments = CircuitBreaker("payments")
        let clock = TestClock()
        let checks = Mutex(0)
        let sut = FlagClient(vendor: StaticVendor([:]))
        let expectedChecks = 0

        func monitor() async throws(NonPositiveHealthCheckInterval) {
            try await sut.monitor(payments, every: interval, clock: clock) {
                checks.withLock { $0 += 1 }
            }
        }

        await #expect(throws: NonPositiveHealthCheckInterval()) { try await monitor() }
        let actualChecks = checks.withLock { $0 }

        #expect(actualChecks == expectedChecks)
    }

    @Test("The smallest positive interval is accepted, and its first check runs")
    func smallestIntervalAccepted() async throws {
        let payments = CircuitBreaker("payments")
        let clock = TestClock()
        let sut = FlagClient(vendor: StaticVendor([:]))
        let started = SingleValueSubject<Void>()

        let monitoring = Task {
            try await sut.monitor(payments, every: .nanoseconds(1), clock: clock) {
                try? started.send()
            }
        }
        try await started.execute()
        monitoring.cancel()
        let actual = await monitoring.result

        #expect(throws: Never.self) { try actual.get() }
    }
}
