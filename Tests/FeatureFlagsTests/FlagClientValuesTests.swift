// Each test is self-contained: it builds its own values and states its own expectations, so it
// can be copied into another file and still run. Nothing here is shared but the imports.
//
// No test sleeps. A stream's first element is requested before the vendor changes, and requesting
// it subscribes the stream to the vendor's, the overrides', the locks' and the breakers' changes,
// so every change after it is heard. A stream ends only when all four end, and the in-memory
// stores' never do, so a test that must see the end of a stream, or count what it emits, ends the
// vendor's changes itself and gives the client a MockOverrideStore, a MockLockStore and a
// MockCircuitBreakerStore whose changes end.

import Afluent
import FeatureFlags
import Mockable
import Testing

@Suite("FlagClient.values(of:in:)", .timeLimit(.minutes(1)))
struct FlagClientValuesTests {
    @Test("A listener gets the flag's value, then its new value after the vendor updates it")
    func initialThenUpdated() async throws {
        let flag = FeatureFlag("new-checkout", default: false)
        let vendor = StaticVendor(["new-checkout": .bool(false)])
        let sut = FlagClient(vendor: vendor)
        let expectedInitial: Bool? = false
        let expectedUpdated: Bool? = true
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        vendor.updateValue(.bool(true), forKey: "new-checkout")
        let actualUpdated = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualUpdated == expectedUpdated)
    }

    @Test("A change that leaves the flag's value as it was emits nothing")
    func sameValueEmitsNothing() async throws {
        // A mock answers 1, 1, then 2, one resolve each. A StaticVendor can't show this: both of
        // its updates would land before the stream resolves again, so it would read 2 either way.
        let flag = FeatureFlag("limit", default: 0)
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
            .resolve(.any, in: .any).willReturn(.int(1))
            .resolve(.any, in: .any).willReturn(.int(2))
        let overrides = MockOverrideStore()
        given(overrides)
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .value(forKey: .any).willReturn(nil)
        let locks = MockLockStore()
        given(locks)
            .changes.willReturn([LockKey]().async.eraseToAnyAsyncSequence())
            .value(for: .any).willReturn(nil)
        let breakers = MockCircuitBreakerStore()
        given(breakers).changes.willReturn([String]().async.eraseToAnyAsyncSequence())
        let sut = FlagClient(vendor: vendor, overrides: overrides, locks: locks, breakers: breakers)
        let expected = [2]
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("limit")
        changes.send("limit")
        changes.send(completion: .finished)
        var actual = [Int]()
        while let value = try await iterator.next() {
            actual.append(value)
        }

        #expect(actual == expected)
    }

    @Test("Cancelling the listening task ends its stream, and later changes reach no one")
    func cancellingStopsDelivery() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let vendor = StaticVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        let firstValueReceived = SingleValueSubject<Void>()
        let expected = [1]
        let listener = Task {
            var received = [Int]()
            do {
                for try await value in sut.values(of: flag) {
                    received.append(value)
                    try? firstValueReceived.send()
                }
            } catch {}
            return received
        }
        try await firstValueReceived.execute()

        listener.cancel()
        vendor.updateValue(.int(2), forKey: "limit")
        let actual = await listener.value

        #expect(actual == expected)
    }

    @Test("Cancelling the listening task cancels its reading of the vendor's changes")
    func cancellingStopsReadingChanges() async throws {
        let flag = FeatureFlag("limit", default: 0)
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
            .name.willReturn("MockVendor")
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
            .resolve(.any, in: .any).willReturn(.int(2))
        let sut = FlagClient(vendor: vendor)
        // The stream reads the vendor's changes from the second value on, so the second value,
        // which this change brings, shows the reading has started.
        changesContinuation.yield("limit")
        let secondValueReceived = SingleValueSubject<Void>()
        let listener = Task {
            for try await value in sut.values(of: flag) where value == 2 {
                try? secondValueReceived.send()
            }
        }
        try await secondValueReceived.execute()
        let expected = true

        listener.cancel()
        let actual = try await readingEndedByCancellation.execute()

        #expect(actual == expected)
    }

    @Test("Cancelling the listening task throws CancellationError from its stream")
    func cancellingThrowsCancellationError() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]))
        let firstValueReceived = SingleValueSubject<Void>()
        let listener = Task {
            for try await _ in sut.values(of: flag) {
                try? firstValueReceived.send()
            }
        }
        try await firstValueReceived.execute()

        listener.cancel()

        await #expect(throws: CancellationError.self) { try await listener.value }
    }

    @Test("Breaking out of the iteration cancels its reading of the vendor's changes")
    func breakingOutStopsReadingChanges() async throws {
        let flag = FeatureFlag("limit", default: 0)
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
            .name.willReturn("MockVendor")
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
            .resolve(.any, in: .any).willReturn(.int(2))
        let sut = FlagClient(vendor: vendor)
        let expected = true
        // Buffered until the stream reads the vendor's changes, which it does for the second value.
        changesContinuation.yield("limit")

        for try await value in sut.values(of: flag) where value == 2 {
            break
        }
        let actual = try await readingEndedByCancellation.execute()

        #expect(actual == expected)
    }

    @Test("A vendor's changes failing ends the stream with that error and cancels the reading of another vendor's")
    func changesFailureStopsReadingOtherVendors() async throws {
        struct ChangesFailed: Error {}
        let flag = FeatureFlag("limit", default: 0)
        let (openChanges, openContinuation) = AsyncStream.makeStream(of: String.self)
        let openReadingEndedByCancellation = SingleValueSubject<Bool>()
        openContinuation.onTermination = { termination in
            if case .cancelled = termination {
                try? openReadingEndedByCancellation.send(true)
            } else {
                try? openReadingEndedByCancellation.send(false)
            }
        }
        let open = MockVendor()
        given(open)
            .name.willReturn("MockVendor")
            .changes.willReturn(openChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
            .resolve(.any, in: .any).willReturn(.int(2))
        let failingChanges = PassthroughSubject<String>()
        let failing = MockVendor()
        given(failing).changes.willReturn(failingChanges.eraseToAnyAsyncSequence())
        let sut = FlagClient(vendors: [open, failing])
        let expected = true
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()
        // The second value comes from the open vendor's changes, so its reading has started.
        openContinuation.yield("limit")
        _ = try await iterator.next()

        failingChanges.send(completion: .failure(ChangesFailed()))

        await #expect(throws: ChangesFailed.self) { try await iterator.next() }
        let actual = try await openReadingEndedByCancellation.execute()
        #expect(actual == expected)
    }

    @Test("A vendor's changes failing ends the stream at once though another vendor's ignore cancellation")
    func changesFailureEndsDespiteVendorIgnoringCancellation() async throws {
        struct ChangesFailed: Error {}
        let flag = FeatureFlag("limit", default: 0)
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
            .name.willReturn("MockVendor")
            .changes.willReturn(ignoringChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
        let failingChanges = PassthroughSubject<String>()
        let failing = MockVendor()
        given(failing).changes.willReturn(failingChanges.eraseToAnyAsyncSequence())
        let sut = FlagClient(vendors: [ignoring, failing])
        let listener = Task {
            for try await _ in sut.values(of: flag) {}
        }
        try await waitingStarted.execute()

        failingChanges.send(completion: .failure(ChangesFailed()))

        await #expect(throws: ChangesFailed.self) { try await listener.value }
        try? release.send()
    }

    @Test("A change to another key doesn't resolve the flag again")
    func otherKeyIgnored() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
            .resolve(.any, in: .any).willReturn(.int(2))
        let overrides = MockOverrideStore()
        given(overrides)
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .value(forKey: .any).willReturn(nil)
        let locks = MockLockStore()
        given(locks)
            .changes.willReturn([LockKey]().async.eraseToAnyAsyncSequence())
            .value(for: .any).willReturn(nil)
        let breakers = MockCircuitBreakerStore()
        given(breakers).changes.willReturn([String]().async.eraseToAnyAsyncSequence())
        let sut = FlagClient(vendor: vendor, overrides: overrides, locks: locks, breakers: breakers)
        let expected = [2]
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("other")
        changes.send("limit")
        changes.send(completion: .finished)
        var actual = [Int]()
        while let value = try await iterator.next() {
            actual.append(value)
        }

        #expect(actual == expected)
        verify(vendor).resolve(.any, in: .any).called(2)
    }

    @Test("A key the vendor stops answering for gives the flag its default value")
    func removedKeyGivesDefault() async throws {
        let flag = FeatureFlag("title", default: "Welcome")
        let vendor = StaticVendor(["title": .string("Hello")])
        let sut = FlagClient(vendor: vendor)
        let expected: String? = "Welcome"
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        vendor.removeValue(forKey: "title")
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("A vendor that throws when the flag is resolved again gives the flag its default value")
    func throwingResolveGivesDefault() async throws {
        let flag = FeatureFlag("new-checkout", default: false)
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.bool(true))
            .resolve(.any, in: .any).willThrow(VendorError.failed)
        let sut = FlagClient(vendor: vendor)
        let expected: Bool? = false
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("new-checkout")
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("Each change is resolved for the flag's key in the context the stream was asked for")
    func changesResolvedInContext() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
            .resolve(.any, in: .any).willReturn(.int(2))
        let sut = FlagClient(vendor: vendor)
        var iterator = sut.values(of: flag, in: context).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("limit")
        _ = try await iterator.next()

        verify(vendor).resolve(.value("limit"), in: .value(context)).called(2)
    }

    @Test("Without a context, changes are resolved for an anonymous one with no attributes")
    func changesResolvedInDefaultContext() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
            .resolve(.any, in: .any).willReturn(.int(2))
        let sut = FlagClient(vendor: vendor)
        let expected = EvaluationContext(targetingKey: nil, attributes: [:])
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("limit")
        _ = try await iterator.next()

        verify(vendor).resolve(.value("limit"), in: .value(expected)).called(2)
    }

    @Test("The stream ends when the vendor's, the overrides', the locks' and the breakers' changes have all ended")
    func endsWithChanges() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let vendorChanges = PassthroughSubject<String>()
        let overrideChanges = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(vendorChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
        let overrides = MockOverrideStore()
        given(overrides)
            .changes.willReturn(overrideChanges.eraseToAnyAsyncSequence())
            .value(forKey: .any).willReturn(nil)
        let lockChanges = PassthroughSubject<LockKey>()
        let locks = MockLockStore()
        given(locks)
            .changes.willReturn(lockChanges.eraseToAnyAsyncSequence())
            .value(for: .any).willReturn(nil)
        let breakerChanges = PassthroughSubject<String>()
        let breakers = MockCircuitBreakerStore()
        given(breakers).changes.willReturn(breakerChanges.eraseToAnyAsyncSequence())
        let sut = FlagClient(vendor: vendor, overrides: overrides, locks: locks, breakers: breakers)
        let expected: Int? = nil
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        vendorChanges.send(completion: .finished)
        overrideChanges.send(completion: .finished)
        lockChanges.send(completion: .finished)
        breakerChanges.send(completion: .finished)
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("After the vendor's changes end, the stream still emits the flag's new overrides")
    func overridesOutliveVendorChanges() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let vendorChanges = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(vendorChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
        let overrides = InMemoryOverrideStore()
        let sut = FlagClient(vendor: vendor, overrides: overrides)
        let expected: Int? = 2
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        vendorChanges.send(completion: .finished)
        overrides.updateValue(.int(2), forKey: "limit")
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("The stream throws the error the vendor's changes fail with")
    func changesFailureIsThrown() async throws {
        struct ChangesFailed: Error {}
        let flag = FeatureFlag("limit", default: 0)
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
        let sut = FlagClient(vendor: vendor)
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send(completion: .failure(ChangesFailed()))

        await #expect(throws: ChangesFailed.self) { try await iterator.next() }
    }

    @Test("The stream throws the error the overrides' changes fail with")
    func overrideChangesFailureIsThrown() async throws {
        struct ChangesFailed: Error {}
        let flag = FeatureFlag("limit", default: 0)
        let changes = PassthroughSubject<String>()
        let overrides = MockOverrideStore()
        given(overrides)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .value(forKey: .any).willReturn(nil)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]), overrides: overrides)
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send(completion: .failure(ChangesFailed()))

        await #expect(throws: ChangesFailed.self) { try await iterator.next() }
    }

    @Test("Nothing is resolved until the stream's first element is requested")
    func lazy() {
        let flag = FeatureFlag("limit", default: 0).guarded(by: CircuitBreaker("limits"), whenTripped: 0)
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(.int(1))
        let overrides = MockOverrideStore()
        given(overrides).value(forKey: .any).willReturn(nil)
        let locks = MockLockStore()
        given(locks).value(for: .any).willReturn(nil)
        let breakers = MockCircuitBreakerStore()
        given(breakers).state(of: .any).willReturn(.tripped([.code]))
        let sut = FlagClient(vendor: vendor, overrides: overrides, locks: locks, breakers: breakers)

        _ = sut.values(of: flag).makeAsyncIterator()

        verify(vendor).resolve(.any, in: .any).called(.never)
        verify(vendor).changes.called(.never)
        verify(overrides).value(forKey: .any).called(.never)
        verify(overrides).changes.called(.never)
        verify(locks).value(for: .any).called(.never)
        verify(locks).changes.called(.never)
        verify(breakers).state(of: .any).called(.never)
        verify(breakers).changes.called(.never)
    }

    @Test("A vendor that doesn't report changes gives the flag's value, then ends with the stores' changes")
    func vendorWithoutChanges() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let overrides = MockOverrideStore()
        given(overrides)
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .value(forKey: .any).willReturn(nil)
        let locks = MockLockStore()
        given(locks)
            .changes.willReturn([LockKey]().async.eraseToAnyAsyncSequence())
            .value(for: .any).willReturn(nil)
        let breakers = MockCircuitBreakerStore()
        given(breakers).changes.willReturn([String]().async.eraseToAnyAsyncSequence())
        let sut = FlagClient(vendor: AnswersOne(), overrides: overrides, locks: locks, breakers: breakers)
        let expected = [1]

        var actual = [Int]()
        for try await value in sut.values(of: flag) {
            actual.append(value)
        }

        #expect(actual == expected)
    }
}

// A vendor that leaves `changes` to the protocol's default, which is what the last test checks; a
// mock implements every requirement, so it can't stand in.
private struct AnswersOne: Vendor {
    func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        .int(1)
    }
}
