// Each test is self-contained; see FlagClientTests.swift. No test sleeps: a stream's first element
// is requested before a breaker changes, which subscribes the stream to the breakers' changes. A
// flag's stream ends only when the vendor's, the overrides', the locks' and the breakers' changes
// all end, so a test that counts what a stream emits ends the changes itself and gives the client
// stores whose changes end.

import Afluent
import FeatureFlags
import Mockable
import Testing

@Suite("FlagClient: circuit breakers", .timeLimit(.minutes(1)))
struct FlagClientCircuitBreakerTests {
    @Test("Tripping a breaker gives every flag it guards its off value, for reason circuitBreaker")
    func tripShutsOffGuardedFlags() {
        let payments = CircuitBreaker("payments")
        let checkout = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let limit = FeatureFlag("limit", default: 0).guarded(by: payments, whenTripped: 3)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true), "limit": .int(10)]))
        let expectedCheckout = FlagEvaluation(value: false, reason: .circuitBreaker)
        let expectedLimit = FlagEvaluation(value: 3, reason: .circuitBreaker)

        sut.trip(payments)
        let actualCheckout = sut.evaluation(of: checkout)
        let actualLimit = sut.evaluation(of: limit)

        #expect(actualCheckout == expectedCheckout)
        #expect(actualLimit == expectedLimit)
    }

    @Test("A tripped breaker wins over an override and a lock")
    func trippedWinsOverOverrideAndLock() throws {
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("limit", default: 0).guarded(by: payments, whenTripped: 3)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]))
        sut.lock(flag)
        try sut.setOverride(.int(5), for: flag)
        let expected = FlagEvaluation(value: 3, reason: .circuitBreaker)

        sut.trip(payments)
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A flag a tripped breaker shuts off doesn't ask the overrides, the locks or the vendor")
    func trippedAsksNothingElse() {
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(.bool(true))
        let overrides = MockOverrideStore()
        given(overrides).value(forKey: .any).willReturn(.bool(true))
        let locks = MockLockStore()
        given(locks).value(for: .any).willReturn(.value(.bool(true)))
        let sut = FlagClient(
            vendor: vendor,
            overrides: overrides,
            locks: locks,
            breakers: InMemoryCircuitBreakerStore(tripped: [payments])
        )
        let expected = FlagEvaluation(value: false, reason: .circuitBreaker)

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
        verify(vendor).resolve(.any, in: .any).called(.never)
        verify(overrides).value(forKey: .any).called(.never)
        verify(locks).value(for: .any).called(.never)
    }

    @Test("The client asks the breakers for each breaker guarding the flag, once")
    func asksBreakersForGuards() {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let flag = FeatureFlag("new-checkout", default: false)
            .guarded(by: payments, whenTripped: false)
            .guarded(by: search, whenTripped: false)
        let breakers = MockCircuitBreakerStore()
        given(breakers).state(of: .any).willReturn(.reset)
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: breakers)

        _ = sut.evaluation(of: flag)

        verify(breakers).state(of: .value(payments)).called(.once)
        verify(breakers).state(of: .value(search)).called(.once)
    }

    @Test("Resetting a breaker restores the flag's previous resolution and emits it")
    func resetRestoresAndEmits() async throws {
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("limit", default: 0).guarded(by: payments, whenTripped: 3)
        let vendor = StaticVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        sut.lock(flag)
        vendor.updateValue(.int(2), forKey: "limit")
        let expectedValues: [Int?] = [1, 3, 1]
        let expected = FlagEvaluation(value: 1, reason: .locked)
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        sut.trip(payments)
        let actualTripped = try await iterator.next()
        sut.reset(payments)
        let actualReset = try await iterator.next()
        let actual = sut.evaluation(of: flag)

        #expect([actualInitial, actualTripped, actualReset] == expectedValues)
        #expect(actual == expected)
    }

    @Test("A breaker tripped while a flag's stream is listening emits the flag's off value")
    func tripWhileListeningEmits() async throws {
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expectedInitial: Bool? = true
        let expectedTripped: Bool? = false
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        sut.trip(payments)
        let actualTripped = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualTripped == expectedTripped)
    }

    @Test("A change to a breaker that doesn't guard the flag doesn't evaluate it again")
    func otherBreakerChangeIgnored() async throws {
        let flag = FeatureFlag("limit", default: 0).guarded(by: CircuitBreaker("payments"), whenTripped: 3)
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
        let overrides = MockOverrideStore()
        given(overrides)
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .value(forKey: .any).willReturn(nil)
        let locks = MockLockStore()
        given(locks)
            .changes.willReturn([LockKey]().async.eraseToAnyAsyncSequence())
            .value(for: .any).willReturn(nil)
        let changes = PassthroughSubject<String>()
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .state(of: .any).willReturn(.reset)
            .state(of: .any).willReturn(.tripped([.code]))
        let sut = FlagClient(vendor: vendor, overrides: overrides, locks: locks, breakers: breakers)
        let expected = [3]
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("search")
        changes.send("payments")
        changes.send(completion: .finished)
        var actual = [Int]()
        while let value = try await iterator.next() {
            actual.append(value)
        }

        #expect(actual == expected)
        verify(breakers).state(of: .any).called(2)
    }

    @Test("The stream throws the error the breakers' changes fail with")
    func breakerChangesFailureIsThrown() async throws {
        struct ChangesFailed: Error {}
        let flag = FeatureFlag("limit", default: 0)
        let changes = PassthroughSubject<String>()
        let breakers = MockCircuitBreakerStore()
        given(breakers).changes.willReturn(changes.eraseToAnyAsyncSequence())
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]), breakers: breakers)
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send(completion: .failure(ChangesFailed()))

        await #expect(throws: ChangesFailed.self) { try await iterator.next() }
    }

    @Test("A flag no breaker guards ignores a tripped breaker")
    func unguardedIgnoresTrip() {
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        sut.trip(payments)
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A flag guarded by another breaker is unaffected by a tripped one")
    func otherBreakerUnaffected() {
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: CircuitBreaker("search"), whenTripped: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        sut.trip(CircuitBreaker("payments"))
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A flag guarded by two breakers has the off value of the one tripped")
    func secondBreakerTripped() {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let flag = FeatureFlag("limit", default: 0)
            .guarded(by: payments, whenTripped: 1)
            .guarded(by: search, whenTripped: 2)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(10)]))
        let expected = FlagEvaluation(value: 2, reason: .circuitBreaker)

        sut.trip(search)
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A flag whose two breakers are both tripped has the off value of the one added first")
    func firstAddedBreakerWins() {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let flag = FeatureFlag("limit", default: 0)
            .guarded(by: search, whenTripped: 2)
            .guarded(by: payments, whenTripped: 1)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(10)]))
        let expected = FlagEvaluation(value: 2, reason: .circuitBreaker)

        sut.trip(payments)
        sut.trip(search)
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("Locking a flag while its breaker is tripped returns the off value, locks the vendor's answer, and resetting gives the locked value")
    func lockWhileTripped() {
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("limit", default: 0).guarded(by: payments, whenTripped: 3)
        let vendor = StaticVendor(["limit": .int(1)])
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendor: vendor, locks: locks)
        sut.trip(payments)
        let expectedLocked = 3
        let expectedStored: LockedValue? = .value(.int(1))
        let expected = FlagEvaluation(value: 1, reason: .locked)

        let actualLocked = sut.lock(flag)
        vendor.updateValue(.int(2), forKey: "limit")
        sut.reset(payments)
        let actual = sut.evaluation(of: flag)

        #expect(actualLocked == expectedLocked)
        #expect(locks.value(for: LockKey(flagKey: "limit")) == expectedStored)
        #expect(actual == expected)
    }

    @Test("A breaker is reset until it is tripped, and tripped until it is reset")
    func stateFollowsTripAndReset() {
        let payments = CircuitBreaker("payments")
        let sut = FlagClient(vendor: StaticVendor([:]))
        let expected: [CircuitBreaker.State] = [.reset, .tripped([.code]), .reset]

        let actualBefore = sut.state(of: payments)
        sut.trip(payments)
        let actualTripped = sut.state(of: payments)
        sut.reset(payments)
        let actualReset = sut.state(of: payments)

        #expect([actualBefore, actualTripped, actualReset] == expected)
    }

    @Test("The client reads a breaker's state from its store")
    func stateReadsStore() {
        let payments = CircuitBreaker("payments")
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: InMemoryCircuitBreakerStore(tripped: [payments]))
        let expected = CircuitBreaker.State.tripped([.code])

        let actual = sut.state(of: payments)

        #expect(actual == expected)
    }

    @Test("Tripping and resetting without a source update the breaker in the client's store by code")
    func tripAndResetUpdateStore() {
        let payments = CircuitBreaker("payments")
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .trip(.any, by: .any).willReturn()
            .reset(.any, by: .any).willReturn()
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: breakers)

        sut.trip(payments)
        sut.reset(payments)

        verify(breakers).trip(.value(payments), by: .value(.code)).called(.once)
        verify(breakers).reset(.value(payments), by: .value(.code)).called(.once)
    }

    @Test("Tripping and resetting by a source update the breaker in the client's store by that source")
    func tripAndResetBySourceUpdateStore() {
        let payments = CircuitBreaker("payments")
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .trip(.any, by: .any).willReturn()
            .reset(.any, by: .any).willReturn()
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: breakers)

        sut.trip(payments, by: .override)
        sut.reset(payments, by: .healthCheck)

        verify(breakers).trip(.value(payments), by: .value(.override)).called(.once)
        verify(breakers).reset(.value(payments), by: .value(.healthCheck)).called(.once)
        verify(breakers).trip(.any, by: .value(.code)).called(.never)
        verify(breakers).reset(.any, by: .value(.code)).called(.never)
    }

    @Test("A reset by one source leaves a trip by another, so the flag stays off until both reset")
    func resetBySourceKeepsOtherTrip() {
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expectedBoth = CircuitBreaker.State.tripped([.code, .override])
        let expectedOverrideOnly = CircuitBreaker.State.tripped([.override])
        let expectedOff = FlagEvaluation(value: false, reason: .circuitBreaker)
        let expectedOn = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        sut.trip(payments)
        sut.trip(payments, by: .override)
        let actualBoth = sut.state(of: payments)
        sut.reset(payments)
        let actualOverrideOnly = sut.state(of: payments)
        let actualOff = sut.evaluation(of: flag)
        sut.reset(payments, by: .override)
        let actualOn = sut.evaluation(of: flag)

        #expect(actualBoth == expectedBoth)
        #expect(actualOverrideOnly == expectedOverrideOnly)
        #expect(actualOff == expectedOff)
        #expect(actualOn == expectedOn)
    }

    @Test("A client made without breakers has every breaker reset, so the vendor answers")
    func defaultStoreIsReset() {
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))
        let expectedState = CircuitBreaker.State.reset

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
        #expect(sut.state(of: payments) == expectedState)
    }

    @Test("A breaker's state stream emits its state, then tripped, then reset")
    func statesEmitTrippedThenReset() async throws {
        let payments = CircuitBreaker("payments")
        let sut = FlagClient(vendor: StaticVendor([:]))
        let expected: [CircuitBreaker.State?] = [.reset, .tripped([.code]), .reset]
        var iterator = sut.states(of: payments).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        sut.trip(payments)
        let actualTripped = try await iterator.next()
        sut.reset(payments)
        let actualReset = try await iterator.next()

        #expect([actualInitial, actualTripped, actualReset] == expected)
    }

    @Test("Cancelling the listening task throws CancellationError from a breaker's state stream")
    func statesCancellingThrowsCancellationError() async throws {
        let payments = CircuitBreaker("payments")
        let sut = FlagClient(vendor: StaticVendor([:]))
        let firstStateReceived = SingleValueSubject<Void>()
        let listener = Task {
            for try await _ in sut.states(of: payments) {
                try? firstStateReceived.send()
            }
        }
        try await firstStateReceived.execute()

        listener.cancel()

        await #expect(throws: CancellationError.self) { try await listener.value }
    }

    @Test("A tripped breaker's state stream starts with tripped")
    func statesStartTripped() async throws {
        let payments = CircuitBreaker("payments")
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: InMemoryCircuitBreakerStore(tripped: [payments]))
        let expected: CircuitBreaker.State? = .tripped([.code])
        var iterator = sut.states(of: payments).makeAsyncIterator()

        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("Tripping a tripped breaker and resetting a reset one emit nothing on its state stream")
    func repeatedTripAndResetEmitNothing() async throws {
        let payments = CircuitBreaker("payments")
        let sut = FlagClient(vendor: StaticVendor([:]))
        let expected: [CircuitBreaker.State?] = [.reset, .tripped([.code]), .reset]
        var iterator = sut.states(of: payments).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        sut.reset(payments)
        sut.trip(payments)
        sut.trip(payments)
        let actualTripped = try await iterator.next()
        sut.reset(payments)
        let actualReset = try await iterator.next()

        #expect([actualInitial, actualTripped, actualReset] == expected)
    }

    @Test("A change that leaves the breaker's state as it was emits nothing on its state stream")
    func sameStateEmitsNothing() async throws {
        // A store that reports every update, unlike the in-memory one: a mock answers reset, then
        // reset, tripped and tripped again.
        let payments = CircuitBreaker("payments")
        let changes = PassthroughSubject<String>()
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .state(of: .any).willReturn(.reset)
            .state(of: .any).willReturn(.reset)
            .state(of: .any).willReturn(.tripped([.code]))
            .state(of: .any).willReturn(.tripped([.code]))
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: breakers)
        let expected: [CircuitBreaker.State] = [.tripped([.code])]
        var iterator = sut.states(of: payments).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("payments")
        changes.send("payments")
        changes.send("payments")
        changes.send(completion: .finished)
        var actual = [CircuitBreaker.State]()
        while let state = try await iterator.next() {
            actual.append(state)
        }

        #expect(actual == expected)
    }

    @Test("A change to another breaker doesn't read the breaker's state again")
    func statesIgnoreOtherBreakers() async throws {
        let payments = CircuitBreaker("payments")
        let changes = PassthroughSubject<String>()
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .state(of: .any).willReturn(.reset)
            .state(of: .any).willReturn(.tripped([.code]))
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: breakers)
        let expected: [CircuitBreaker.State] = [.tripped([.code])]
        var iterator = sut.states(of: payments).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("search")
        changes.send("payments")
        changes.send(completion: .finished)
        var actual = [CircuitBreaker.State]()
        while let state = try await iterator.next() {
            actual.append(state)
        }

        #expect(actual == expected)
        verify(breakers).state(of: .value(payments)).called(2)
    }

    @Test("A breaker's state stream ends when the breakers' changes end")
    func statesEndWithChanges() async throws {
        let payments = CircuitBreaker("payments")
        let changes = PassthroughSubject<String>()
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .state(of: .any).willReturn(.reset)
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: breakers)
        let expected: CircuitBreaker.State? = nil
        var iterator = sut.states(of: payments).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send(completion: .finished)
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("A breaker's state stream throws the error the breakers' changes fail with")
    func statesThrowChangesFailure() async throws {
        struct ChangesFailed: Error {}
        let payments = CircuitBreaker("payments")
        let changes = PassthroughSubject<String>()
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .state(of: .any).willReturn(.reset)
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: breakers)
        var iterator = sut.states(of: payments).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send(completion: .failure(ChangesFailed()))

        await #expect(throws: ChangesFailed.self) { try await iterator.next() }
    }

    @Test("Nothing is read until a breaker's state stream's first element is requested")
    func statesLazy() {
        let breakers = MockCircuitBreakerStore()
        given(breakers).state(of: .any).willReturn(.reset)
        let sut = FlagClient(vendor: StaticVendor([:]), breakers: breakers)

        _ = sut.states(of: CircuitBreaker("payments")).makeAsyncIterator()

        verify(breakers).state(of: .any).called(.never)
        verify(breakers).changes.called(.never)
    }
}
