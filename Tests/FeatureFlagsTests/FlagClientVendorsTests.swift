// Each test is self-contained; see FlagClientTests.swift. No test sleeps: a stream's first element
// is requested before any vendor changes, which subscribes it to every vendor's changes, and a test
// that counts what a stream emits ends every source's changes itself.

import Afluent
import FeatureFlags
import Mockable
import Testing

@Suite("FlagClient: several vendors in priority order", .timeLimit(.minutes(1)))
struct FlagClientVendorsTests {
    @Test("When two vendors answer, the first one's value wins, named in the reason")
    func firstAnswerWins() {
        let flag = FeatureFlag("new-checkout", default: false)
        let remote = StaticVendor(["new-checkout": .bool(true)], name: "remote")
        let bundled = StaticVendor(["new-checkout": .bool(false)], name: "bundled")
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "remote"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("When the first vendor has no answer, the second one answers")
    func secondAnswersWhenFirstHasNone() {
        let flag = FeatureFlag("limit", default: 0)
        let remote = StaticVendor(["other": .int(1)], name: "remote")
        let bundled = StaticVendor(["limit": .int(5)], name: "bundled")
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 5, reason: .resolved(by: "bundled"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("When the first vendor throws, the second one answers")
    func secondAnswersWhenFirstThrows() {
        let flag = FeatureFlag("limit", default: 0)
        let remote = MockVendor()
        given(remote).resolve(.any, in: .any).willThrow(VendorError.failed)
        let bundled = StaticVendor(["limit": .int(5)], name: "bundled")
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 5, reason: .resolved(by: "bundled"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("When the first vendor isn't ready, the second one answers")
    func secondAnswersWhenFirstIsNotReady() {
        let flag = FeatureFlag("limit", default: 0)
        let remote = MockVendor()
        given(remote).resolve(.any, in: .any).willThrow(VendorError.notReady)
        let bundled = StaticVendor(["limit": .int(5)], name: "bundled")
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 5, reason: .resolved(by: "bundled"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("When the first vendor isn't ready and the second has no answer, the default's reason is error(vendorNotReady)")
    func defaultWhenFirstIsNotReadyAndSecondHasNone() {
        let flag = FeatureFlag("limit", default: 3)
        let remote = MockVendor()
        given(remote).resolve(.any, in: .any).willThrow(VendorError.notReady)
        let bundled = StaticVendor([:], name: "bundled")
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 3, reason: .error(.vendorNotReady))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("When a vendor that isn't ready comes before one that failed, the reason is error(vendorNotReady)")
    func notReadyThenFailed() {
        let flag = FeatureFlag("limit", default: 3)
        let remote = MockVendor()
        given(remote).resolve(.any, in: .any).willThrow(VendorError.notReady)
        let bundled = MockVendor()
        given(bundled).resolve(.any, in: .any).willThrow(VendorError.failed)
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 3, reason: .error(.vendorNotReady))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("When a vendor that failed comes before one that isn't ready, the reason is error(vendorFailure)")
    func failedThenNotReady() {
        let flag = FeatureFlag("limit", default: 3)
        let remote = MockVendor()
        given(remote).resolve(.any, in: .any).willThrow(VendorError.failed)
        let bundled = MockVendor()
        given(bundled).resolve(.any, in: .any).willThrow(VendorError.notReady)
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 3, reason: .error(.vendorFailure))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("When the first vendor answers with another type, the second one answers")
    func secondAnswersWhenFirstMismatches() {
        let flag = FeatureFlag("limit", default: 0)
        let remote = StaticVendor(["limit": .string("five")], name: "remote")
        let bundled = StaticVendor(["limit": .int(5)], name: "bundled")
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 5, reason: .resolved(by: "bundled"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("With three vendors, the third answers when the first has none and the second throws")
    func thirdAnswers() {
        let flag = FeatureFlag("title", default: "Welcome")
        let first = StaticVendor([:], name: "first")
        let second = MockVendor()
        given(second).resolve(.any, in: .any).willThrow(VendorError.failed)
        let third = StaticVendor(["title": .string("Hello")], name: "third")
        let sut = FlagClient(vendors: [first, second, third])
        let expected = FlagEvaluation(value: "Hello", reason: .resolved(by: "third"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("With no vendors, a flag has its default value, for reason default")
    func noVendors() {
        let flag = FeatureFlag("limit", default: 3)
        let sut = FlagClient(vendors: [])
        let expected = FlagEvaluation(value: 3, reason: .default)

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("When no vendor answers, a flag has its default value, for reason default")
    func noneAnswers() {
        let flag = FeatureFlag("limit", default: 3)
        let sut = FlagClient(vendors: [StaticVendor([:], name: "remote"), StaticVendor([:], name: "bundled")])
        let expected = FlagEvaluation(value: 3, reason: .default)

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("When a throw comes before a type mismatch, the reason is error(vendorFailure)")
    func throwThenMismatch() {
        let flag = FeatureFlag("limit", default: 3)
        let remote = MockVendor()
        given(remote).resolve(.any, in: .any).willThrow(VendorError.failed)
        let bundled = StaticVendor(["limit": .bool(true)], name: "bundled")
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 3, reason: .error(.vendorFailure))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("When a type mismatch comes before a throw, the reason is error(typeMismatch)")
    func mismatchThenThrow() {
        let flag = FeatureFlag("limit", default: 3)
        let remote = StaticVendor(["limit": .bool(true)], name: "remote")
        let bundled = MockVendor()
        given(bundled).resolve(.any, in: .any).willThrow(VendorError.failed)
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 3, reason: .error(.typeMismatch))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A failure after a vendor with no answer still gives its error reason")
    func failureAfterMissing() {
        let flag = FeatureFlag("limit", default: 3)
        let remote = StaticVendor([:], name: "remote")
        let bundled = MockVendor()
        given(bundled).resolve(.any, in: .any).willThrow(VendorError.failed)
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 3, reason: .error(.vendorFailure))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A vendor with no answer after a failing one leaves the failure's reason")
    func missingAfterFailure() {
        let flag = FeatureFlag("limit", default: 3)
        let remote = StaticVendor(["limit": .string("three")], name: "remote")
        let bundled = StaticVendor([:], name: "bundled")
        let sut = FlagClient(vendors: [remote, bundled])
        let expected = FlagEvaluation(value: 3, reason: .error(.typeMismatch))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("The vendors after the one that answered aren't asked")
    func laterVendorsNotAsked() {
        let flag = FeatureFlag("limit", default: 0)
        let remote = StaticVendor(["limit": .int(1)], name: "remote")
        let bundled = MockVendor()
        given(bundled).resolve(.any, in: .any).willReturn(.int(2))
        let sut = FlagClient(vendors: [remote, bundled])

        _ = sut.evaluation(of: flag)

        verify(bundled).resolve(.any, in: .any).called(.never)
    }

    @Test("Each vendor up to the one that answers is asked for the flag's key in the context given, once")
    func eachAskedInContext() {
        let flag = FeatureFlag("limit", default: 0)
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])
        let remote = MockVendor()
        given(remote).resolve(.any, in: .any).willReturn(nil)
        let bundled = MockVendor()
        given(bundled)
            .name.willReturn("bundled")
            .resolve(.any, in: .any).willReturn(.int(2))
        let sut = FlagClient(vendors: [remote, bundled])

        _ = sut.evaluation(of: flag, in: context)

        verify(remote).resolve(.value("limit"), in: .value(context)).called(.once)
        verify(bundled).resolve(.value("limit"), in: .value(context)).called(.once)
    }

    @Test("A client of one vendor holds just that vendor")
    func singleVendorInit() {
        let vendor = StaticVendor([:], name: "only")
        let expected = ["only"]

        let actual = FlagClient(vendor: vendor).vendors.map(\.name)

        #expect(actual == expected)
    }

    @Test("A client holds its vendors in the order given")
    func vendorsInOrder() {
        let expected = ["remote", "bundled", "defaults"]

        let actual = FlagClient(vendors: [
            StaticVendor([:], name: "remote"),
            StaticVendor([:], name: "bundled"),
            StaticVendor([:], name: "defaults")
        ]).vendors.map(\.name)

        #expect(actual == expected)
    }

    @Test("A vendor that doesn't implement name is named after its type")
    func defaultName() {
        let flag = FeatureFlag("limit", default: 0)
        let sut = FlagClient(vendor: AnswersTwo())
        let expectedName = "AnswersTwo"
        let expected = FlagEvaluation(value: 2, reason: .resolved(by: "AnswersTwo"))

        let actual = sut.evaluation(of: flag)

        #expect(AnswersTwo().name == expectedName)
        #expect(actual == expected)
    }

    @Test("Locking captures the first vendor answer the flag's type holds")
    func lockCapturesFirstUsableAnswer() {
        let flag = FeatureFlag("limit", default: 0)
        let first = StaticVendor([:], name: "first")
        let second = StaticVendor(["limit": .string("two")], name: "second")
        let third = StaticVendor(["limit": .int(3)], name: "third")
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendors: [first, second, third], locks: locks)
        let expectedLocked: LockedValue? = .value(.int(3))
        let expectedValue = 3

        let actual = sut.lock(flag)
        first.updateValue(.int(1), forKey: "limit")

        #expect(actual == expectedValue)
        #expect(locks.value(for: LockKey(flagKey: "limit")) == expectedLocked)
        #expect(sut.value(of: flag) == expectedValue)
    }

    @Test("Locking a flag the first vendor answers for doesn't ask the vendors after it")
    func lockAsksNoLaterVendor() {
        let flag = FeatureFlag("limit", default: 0)
        let bundled = MockVendor()
        given(bundled).resolve(.any, in: .any).willReturn(.int(2))
        let sut = FlagClient(vendors: [StaticVendor(["limit": .int(1)], name: "remote"), bundled])

        sut.lock(flag)

        verify(bundled).resolve(.any, in: .any).called(.never)
    }

    @Test("Locking a flag no vendor answers usably for locks it at its default")
    func lockWithoutUsableAnswer() {
        let flag = FeatureFlag("limit", default: 4)
        let remote = MockVendor()
        given(remote).resolve(.any, in: .any).willThrow(VendorError.failed)
        let bundled = StaticVendor(["limit": .bool(true)], name: "bundled")
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendors: [remote, bundled], locks: locks)
        let expectedLocked: LockedValue? = .default
        let expectedValue = 4

        let actual = sut.lock(flag)

        #expect(actual == expectedValue)
        #expect(locks.value(for: LockKey(flagKey: "limit")) == expectedLocked)
    }

    @Test("A change in a lower-priority vendor that a higher one shadows emits nothing")
    func shadowedChangeEmitsNothing() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let remote = MockVendor()
        given(remote)
            .name.willReturn("remote")
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
        let bundledChanges = PassthroughSubject<String>()
        let bundled = MockVendor()
        given(bundled)
            .changes.willReturn(bundledChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(5))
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
        let sut = FlagClient(vendors: [remote, bundled], overrides: overrides, locks: locks, breakers: breakers)
        let expectedInitial: Int? = 1
        let expected = [Int]()
        var iterator = sut.values(of: flag).makeAsyncIterator()
        let actualInitial = try await iterator.next()

        bundledChanges.send("limit")
        bundledChanges.send(completion: .finished)
        var actual = [Int]()
        while let value = try await iterator.next() {
            actual.append(value)
        }

        #expect(actualInitial == expectedInitial)
        #expect(actual == expected)
        verify(remote).resolve(.any, in: .any).called(2)
        verify(bundled).resolve(.any, in: .any).called(.never)
    }

    @Test("A change in the vendor whose answer wins emits the new value")
    func winningChangeEmits() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let remote = StaticVendor(["limit": .int(1)], name: "remote")
        let bundled = StaticVendor(["limit": .int(5)], name: "bundled")
        let sut = FlagClient(vendors: [remote, bundled])
        let expectedInitial: Int? = 1
        let expectedUpdated: Int? = 2
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        remote.updateValue(.int(2), forKey: "limit")
        let actualUpdated = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualUpdated == expectedUpdated)
    }

    @Test("A change in a lower-priority vendor emits when the vendors above it have no answer")
    func lowerChangeEmitsWhenUnshadowed() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let remote = StaticVendor([:], name: "remote")
        let bundled = StaticVendor([:], name: "bundled")
        let defaults = StaticVendor(["limit": .int(1)], name: "defaults")
        let sut = FlagClient(vendors: [remote, bundled, defaults])
        let expectedInitial: Int? = 1
        let expectedUpdated: Int? = 2
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        defaults.updateValue(.int(2), forKey: "limit")
        let actualUpdated = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualUpdated == expectedUpdated)
    }

    @Test("A higher-priority vendor that starts answering takes over from the lower one")
    func higherStartsAnswering() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let remote = StaticVendor([:], name: "remote")
        let bundled = StaticVendor(["limit": .int(5)], name: "bundled")
        let sut = FlagClient(vendors: [remote, bundled])
        let expectedInitial: Int? = 5
        let expectedUpdated: Int? = 9
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        remote.updateValue(.int(9), forKey: "limit")
        let actualUpdated = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualUpdated == expectedUpdated)
    }

    @Test("The stream ends when every vendor's changes and the stores' have ended")
    func endsWhenEveryVendorEnds() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let remoteChanges = PassthroughSubject<String>()
        let remote = MockVendor()
        given(remote)
            .changes.willReturn(remoteChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(nil)
        let bundledChanges = PassthroughSubject<String>()
        let bundled = MockVendor()
        given(bundled)
            .changes.willReturn(bundledChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(nil)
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
        let sut = FlagClient(vendors: [remote, bundled], overrides: overrides, locks: locks, breakers: breakers)
        let expected: Int? = nil
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        remoteChanges.send(completion: .finished)
        bundledChanges.send(completion: .finished)
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("With no vendors, the stream gives the default value, then the flag's overrides")
    func noVendorsStream() async throws {
        let flag = FeatureFlag("limit", default: 3)
        let overrides = InMemoryOverrideStore()
        let sut = FlagClient(vendors: [], overrides: overrides)
        let expectedInitial: Int? = 3
        let expectedUpdated: Int? = 7
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        overrides.updateValue(.int(7), forKey: "limit")
        let actualUpdated = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualUpdated == expectedUpdated)
    }
}

// A vendor that leaves `name` to the protocol's default, which `defaultName` checks; a mock
// implements every requirement, so it can't stand in.
private struct AnswersTwo: Vendor {
    func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        .int(2)
    }
}
