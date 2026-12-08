// Each test is self-contained; see FlagClientTests.swift. No test sleeps: a stream's first element
// is requested before a vendor's value changes, which subscribes the stream to the vendor's
// changes. A breaker's vendor flag is worked out from the vendors each time its state is read, so
// these tests change it through a StaticVendor or a mock's answers.

import Afluent
import FeatureFlags
import Mockable
import Testing

@Suite("FlagClient: a breaker's vendor flag", .timeLimit(.minutes(1)))
struct FlagClientVendorBreakerTests {
    @Test("A vendor answering true for a breaker's vendor key trips it by vendor, shutting off the flags it guards")
    func vendorTrueTrips() {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true), "payments-kill": .bool(true)]))
        let expectedState = CircuitBreaker.State.tripped([.vendor])
        let expected = FlagEvaluation(value: false, reason: .circuitBreaker)

        let actualState = sut.state(of: payments)
        let actual = sut.evaluation(of: flag)

        #expect(actualState == expectedState)
        #expect(actual == expected)
    }

    @Test(
        "A vendor answering false, another type or nothing for the vendor key leaves the breaker reset",
        arguments: [FlagValue.bool(false), .string("true"), .int(1), nil]
    )
    func vendorOtherAnswerDoesNotTrip(answer: FlagValue?) {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let values: [String: FlagValue] = ["new-checkout": .bool(true)]
        let sut = FlagClient(vendor: StaticVendor(values.merging(answer.map { ["payments-kill": $0] } ?? [:]) { $1 }))
        let expectedState = CircuitBreaker.State.reset
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        let actualState = sut.state(of: payments)
        let actual = sut.evaluation(of: flag)

        #expect(actualState == expectedState)
        #expect(actual == expected)
    }

    @Test("A vendor that throws for the vendor key leaves the breaker reset", arguments: [VendorError.notReady, .failed])
    func vendorThrowsDoesNotTrip(error: VendorError) {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willThrow(error)
        let sut = FlagClient(vendor: vendor)
        let expected = CircuitBreaker.State.reset

        let actual = sut.state(of: payments)

        #expect(actual == expected)
    }

    @Test("A vendor that throws, answers another type or has no answer passes the vendor key to the next vendor")
    func failingVendorPassesToNext() {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let throwing = MockVendor()
        given(throwing).resolve(.any, in: .any).willThrow(.failed)
        let sut = FlagClient(vendors: [
            throwing,
            StaticVendor(["payments-kill": .string("true")]),
            StaticVendor([:]),
            StaticVendor(["payments-kill": .bool(true)])
        ])
        let expected = CircuitBreaker.State.tripped([.vendor])

        let actual = sut.state(of: payments)

        #expect(actual == expected)
    }

    @Test("The first vendor's Boolean answer decides, and the vendors after it aren't asked")
    func firstBooleanAnswerDecides() {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let later = MockVendor()
        given(later).resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendors: [StaticVendor(["payments-kill": .bool(false)]), later])
        let expected = CircuitBreaker.State.reset

        let actual = sut.state(of: payments)

        #expect(actual == expected)
        verify(later).resolve(.any, in: .any).called(.never)
    }

    @Test("An override or a lock of the vendor key doesn't trip the breaker: only the vendors are asked")
    func overridesAndLocksIgnored() {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let sut = FlagClient(
            vendor: StaticVendor(["payments-kill": .bool(false)]),
            overrides: InMemoryOverrideStore(["payments-kill": .bool(true)]),
            locks: InMemoryLockStore([LockKey(flagKey: "payments-kill"): .value(.bool(true))])
        )
        let expected = CircuitBreaker.State.reset

        let actual = sut.state(of: payments)

        #expect(actual == expected)
    }

    @Test("A breaker without a vendor key asks no vendor")
    func noVendorKeyAsksNothing() {
        let payments = CircuitBreaker("payments")
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendor: vendor)
        let expected = CircuitBreaker.State.reset

        let actual = sut.state(of: payments)

        #expect(actual == expected)
        verify(vendor).resolve(.any, in: .any).called(.never)
    }

    @Test("The vendor flag is resolved in the context the state is read for")
    func statePassesContext() {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let context = EvaluationContext(targetingKey: "user-1")
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendor: vendor)

        _ = sut.state(of: payments, in: context)

        verify(vendor).resolve(.value("payments-kill"), in: .value(context)).called(.once)
    }

    @Test("Without a context, the vendor flag is resolved for an anonymous one with no attributes")
    func stateDefaultContext() {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendor: vendor)
        let expected = EvaluationContext()

        _ = sut.state(of: payments)

        verify(vendor).resolve(.value("payments-kill"), in: .value(expected)).called(.once)
    }

    @Test("A guarded flag's evaluation resolves the breaker's vendor flag in the evaluation's context")
    func evaluationPassesContext() {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let context = EvaluationContext(targetingKey: "user-1")
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendor: vendor)
        let expected = FlagEvaluation(value: false, reason: .circuitBreaker)

        let actual = sut.evaluation(of: flag, in: context)

        #expect(actual == expected)
        verify(vendor).resolve(.value("payments-kill"), in: .value(context)).called(.once)
    }

    @Test("Resets by code or by vendor leave the vendor flag's trip in place while it answers true")
    func resetsLeaveVendorTrip() {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let sut = FlagClient(vendor: StaticVendor(["payments-kill": .bool(true)]))
        let expected = CircuitBreaker.State.tripped([.vendor])

        sut.reset(payments)
        sut.reset(payments, by: .vendor)
        let actual = sut.state(of: payments)

        #expect(actual == expected)
    }

    @Test("A trip by code and by the vendor flag are both reported, and the vendor turning false leaves code's")
    func codeAndVendorCombine() {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let vendor = StaticVendor(["payments-kill": .bool(true)])
        let sut = FlagClient(vendor: vendor)
        let expected: [CircuitBreaker.State] = [.tripped([.code, .vendor]), .tripped([.code])]

        sut.trip(payments)
        let actualBoth = sut.state(of: payments)
        vendor.updateValue(.bool(false), forKey: "payments-kill")
        let actualCode = sut.state(of: payments)

        #expect([actualBoth, actualCode] == expected)
    }

    @Test("A guarded flag's stream emits the off value as the vendor flag turns true, and its value as it turns false")
    func valuesFollowVendorFlag() async throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let flag = FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let vendor = StaticVendor(["new-checkout": .bool(true), "payments-kill": .bool(false)])
        let sut = FlagClient(vendor: vendor)
        let expected: [Bool?] = [true, false, true]
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        vendor.updateValue(.bool(true), forKey: "payments-kill")
        let actualTripped = try await iterator.next()
        vendor.removeValue(forKey: "payments-kill")
        let actualReset = try await iterator.next()

        #expect([actualInitial, actualTripped, actualReset] == expected)
    }

    @Test("A guarded flag's stream resolves the vendor flag in its context")
    func valuesPassContext() async throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let flag = FeatureFlag("new-checkout", default: true).guarded(by: payments, whenTripped: false)
        let context = EvaluationContext(targetingKey: "user-1")
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendor: vendor)
        let expected: Bool? = false
        var iterator = sut.values(of: flag, in: context).makeAsyncIterator()

        let actual = try await iterator.next()

        #expect(actual == expected)
        verify(vendor).resolve(.value("payments-kill"), in: .value(context)).called(.once)
    }

    @Test("A change to a vendor key no guarding breaker names doesn't evaluate the flag again")
    func otherVendorKeyIgnored() async throws {
        let flag = FeatureFlag("limit", default: 0)
            .guarded(by: CircuitBreaker("payments", vendorKey: "payments-kill"), whenTripped: 3)
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.value("limit"), in: .any).willReturn(.int(1))
            .resolve(.value("payments-kill"), in: .any).willReturn(.bool(false))
            .resolve(.value("payments-kill"), in: .any).willReturn(.bool(true))
        let breakerChanges = PassthroughSubject<String>()
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .changes.willReturn(breakerChanges.eraseToAnyAsyncSequence())
            .state(of: .any).willReturn(.reset)
        let sut = FlagClient(
            vendor: vendor,
            overrides: InMemoryOverrideStore(),
            locks: InMemoryLockStore(),
            breakers: breakers
        )
        let expected: Int? = 3
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("search-kill")
        changes.send("payments-kill")
        let actual = try await iterator.next()

        #expect(actual == expected)
        verify(vendor).resolve(.value("payments-kill"), in: .any).called(2)
    }

    @Test("A breaker's state stream emits tripped by vendor as its vendor flag turns true, then reset")
    func statesFollowVendorFlag() async throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let vendor = StaticVendor([:])
        let sut = FlagClient(vendor: vendor)
        let expected: [CircuitBreaker.State?] = [.reset, .tripped([.vendor]), .reset]
        var iterator = sut.states(of: payments).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        vendor.updateValue(.bool(true), forKey: "payments-kill")
        let actualTripped = try await iterator.next()
        vendor.updateValue(.bool(false), forKey: "payments-kill")
        let actualReset = try await iterator.next()

        #expect([actualInitial, actualTripped, actualReset] == expected)
    }

    @Test("A breaker's state stream follows every vendor's changes, not only the first's")
    func statesFollowEveryVendor() async throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let first = StaticVendor([:], name: "first")
        let second = StaticVendor([:], name: "second")
        let sut = FlagClient(vendors: [first, second])
        let expected: [CircuitBreaker.State?] = [.reset, .tripped([.vendor])]
        var iterator = sut.states(of: payments).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        second.updateValue(.bool(true), forKey: "payments-kill")
        let actualTripped = try await iterator.next()

        #expect([actualInitial, actualTripped] == expected)
    }

    @Test("A breaker's state stream resolves the vendor flag in its context")
    func statesPassContext() async throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let context = EvaluationContext(targetingKey: "user-1")
        let vendor = MockVendor()
        given(vendor)
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendor: vendor)
        let expected: CircuitBreaker.State? = .tripped([.vendor])
        var iterator = sut.states(of: payments, in: context).makeAsyncIterator()

        let actual = try await iterator.next()

        #expect(actual == expected)
        verify(vendor).resolve(.value("payments-kill"), in: .value(context)).called(.once)
    }

    @Test("A breaker's state stream resolves the vendor flag in its context after each change too")
    func statesChangePassContext() async throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let context = EvaluationContext(targetingKey: "user-1")
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.bool(false))
            .resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendor: vendor)
        let expected: CircuitBreaker.State? = .tripped([.vendor])
        var iterator = sut.states(of: payments, in: context).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("payments-kill")
        let actual = try await iterator.next()

        #expect(actual == expected)
        verify(vendor).resolve(.value("payments-kill"), in: .value(context)).called(2)
    }

    @Test("A change to another vendor key doesn't read the breaker's state again")
    func statesIgnoreOtherVendorKeys() async throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.bool(false))
            .resolve(.any, in: .any).willReturn(.bool(true))
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .state(of: .any).willReturn(.reset)
        let sut = FlagClient(vendor: vendor, breakers: breakers)
        let expected: [CircuitBreaker.State] = [.tripped([.vendor])]
        var iterator = sut.states(of: payments).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("search-kill")
        changes.send("payments-kill")
        changes.send(completion: .finished)
        var actual = [CircuitBreaker.State]()
        while let state = try await iterator.next() {
            actual.append(state)
        }

        #expect(actual == expected)
        verify(vendor).resolve(.any, in: .any).called(2)
    }

    @Test("A breaker with a vendor key's state stream still follows the breakers' changes")
    func statesWithVendorKeyFollowStore() async throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let sut = FlagClient(vendor: StaticVendor([:]))
        let expected: [CircuitBreaker.State?] = [.reset, .tripped([.code])]
        var iterator = sut.states(of: payments).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        sut.trip(payments)
        let actualTripped = try await iterator.next()

        #expect([actualInitial, actualTripped] == expected)
    }

    @Test("A breaker without a vendor key's state stream doesn't listen to the vendors")
    func statesWithoutVendorKeyIgnoreVendors() async throws {
        let payments = CircuitBreaker("payments")
        let vendor = MockVendor()
        given(vendor).changes.willReturn([String]().async.eraseToAnyAsyncSequence())
        let sut = FlagClient(vendor: vendor)
        var iterator = sut.states(of: payments).makeAsyncIterator()

        _ = try await iterator.next()

        verify(vendor).changes.called(.never)
    }

    @Test("A breaker's state stream throws the error a vendor's changes fail with")
    func statesThrowVendorChangesFailure() async throws {
        struct ChangesFailed: Error {}
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(nil)
        let sut = FlagClient(vendor: vendor)
        var iterator = sut.states(of: payments).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send(completion: .failure(ChangesFailed()))

        await #expect(throws: ChangesFailed.self) { try await iterator.next() }
    }

    @Test("Cancelling a breaker's state stream's listening task cancels its reading of the vendor's changes")
    func statesCancellingStopsReadingVendorChanges() async throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let (changes, changesContinuation) = AsyncStream.makeStream(of: String.self)
        let readingEndedByCancellation = SingleValueSubject<Bool>()
        changesContinuation.onTermination = { termination in
            if case .cancelled = termination {
                try? readingEndedByCancellation.send(true)
            } else {
                try? readingEndedByCancellation.send(false)
            }
        }
        let vendor = MockVendor()
        given(vendor)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(nil)
            .resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendor: vendor)
        // The stream reads the vendor's changes from the second state on, so the second state,
        // which this change brings, shows the reading has started.
        changesContinuation.yield("payments-kill")
        let secondStateReceived = SingleValueSubject<Void>()
        let listener = Task {
            for try await state in sut.states(of: payments) where state != .reset {
                try? secondStateReceived.send()
            }
        }
        try await secondStateReceived.execute()
        let expected = true

        listener.cancel()
        let actual = try await readingEndedByCancellation.execute()

        #expect(actual == expected)
    }

    @Test("A vendor's changes failing ends a breaker's state stream at once though another vendor's ignore cancellation")
    func statesChangesFailureEndsDespiteVendorIgnoringCancellation() async throws {
        struct ChangesFailed: Error {}
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        // Its one element waits in an unstructured task, which the stream's cancellation doesn't
        // reach, so these changes end only when the test opens the gate.
        let release = SingleValueSubject<Void>()
        let waitingStarted = SingleValueSubject<Void>()
        let ignoringChanges = AsyncThrowingStream<String, any Error> {
            try? waitingStarted.send()
            try await Task { try await release.execute() }.value
            return nil
        }
        let ignoring = MockVendor()
        given(ignoring)
            .changes.willReturn(ignoringChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(nil)
        let failingChanges = PassthroughSubject<String>()
        let failing = MockVendor()
        given(failing)
            .changes.willReturn(failingChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(nil)
        let sut = FlagClient(vendors: [ignoring, failing])
        let listener = Task {
            for try await _ in sut.states(of: payments) {}
        }
        try await waitingStarted.execute()

        failingChanges.send(completion: .failure(ChangesFailed()))

        await #expect(throws: ChangesFailed.self) { try await listener.value }
        try? release.send()
    }

    @Test("A breaker with a vendor key's state stream ends once the breakers' and every vendor's changes end")
    func statesEndWithVendorChanges() async throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let vendorChanges = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .changes.willReturn(vendorChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(nil)
            .resolve(.any, in: .any).willReturn(.bool(true))
        let breakerChanges = PassthroughSubject<String>()
        let breakers = MockCircuitBreakerStore()
        given(breakers)
            .changes.willReturn(breakerChanges.eraseToAnyAsyncSequence())
            .state(of: .any).willReturn(.reset)
        let sut = FlagClient(vendor: vendor, breakers: breakers)
        let expected: [CircuitBreaker.State?] = [.tripped([.vendor]), nil]
        var iterator = sut.states(of: payments).makeAsyncIterator()
        _ = try await iterator.next()

        breakerChanges.send(completion: .finished)
        vendorChanges.send("payments-kill")
        let actualTripped = try await iterator.next()
        vendorChanges.send(completion: .finished)
        let actualEnd = try await iterator.next()

        #expect([actualTripped, actualEnd] == expected)
    }
}
