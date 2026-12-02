// Each test is self-contained; see FlagClientTests.swift. No test sleeps: a stream's first element
// is requested before a lock changes, which subscribes the stream to every source. A test that
// counts what a stream did ends every source's changes itself.

import Afluent
import FeatureFlags
import Mockable
import Testing

@Suite("FlagClient: locks per subject", .timeLimit(.minutes(1)))
struct FlagClientSubjectLockTests {
    @Test("Two contexts through one client never see each other's locks")
    func subjectsKeepTheirOwnLocks() {
        let flag = FeatureFlag("limit", default: 0)
        let first = EvaluationContext(targetingKey: "user-1")
        let second = EvaluationContext(targetingKey: "user-2")
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .resolve(.any, in: .value(first)).willReturn(.int(1))
            .resolve(.any, in: .value(second)).willReturn(.int(2))
        let sut = FlagClient(vendor: vendor)
        let expectedFirstLocked = FlagEvaluation(value: 1, reason: .locked)
        let expectedSecondBeforeItsLock = FlagEvaluation(value: 2, reason: .resolved(by: "MockVendor"))
        let expectedSecondLocked = FlagEvaluation(value: 2, reason: .locked)
        let expectedFirstUnlocked = FlagEvaluation(value: 1, reason: .resolved(by: "MockVendor"))

        sut.lock(flag, in: first)
        let actualSecondBeforeItsLock = sut.evaluation(of: flag, in: second)
        sut.lock(flag, in: second)
        let actualFirstLocked = sut.evaluation(of: flag, in: first)
        sut.unlock(flag, in: first)
        let actualFirstUnlocked = sut.evaluation(of: flag, in: first)
        let actualSecondLocked = sut.evaluation(of: flag, in: second)

        #expect(actualSecondBeforeItsLock == expectedSecondBeforeItsLock)
        #expect(actualFirstLocked == expectedFirstLocked)
        #expect(actualFirstUnlocked == expectedFirstUnlocked)
        #expect(actualSecondLocked == expectedSecondLocked)
    }

    @Test("Locking stores the value under the flag's key and the context's targeting key")
    func lockStoresUnderSubject() {
        let flag = FeatureFlag("limit", default: 0)
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]), locks: locks)
        let expected: LockedValue? = .value(.int(1))

        sut.lock(flag, in: EvaluationContext(targetingKey: "user-1"))
        let actual = locks.value(for: LockKey(flagKey: "limit", targetingKey: "user-1"))

        #expect(actual == expected)
        #expect(locks.value(for: LockKey(flagKey: "limit")) == nil)
    }

    @Test("Contexts without a targeting key share the anonymous subject's locks, whatever their attributes")
    func anonymousContextsShareLocks() {
        let flag = FeatureFlag("limit", default: 0)
        let vendor = StaticVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        let expected = FlagEvaluation(value: 1, reason: .locked)

        sut.lock(flag, in: EvaluationContext(attributes: ["plan": .string("pro")]))
        vendor.updateValue(.int(2), forKey: "limit")
        let actual = sut.evaluation(of: flag, in: EvaluationContext(attributes: ["plan": .string("free")]))

        #expect(actual == expected)
    }

    @Test("A named subject doesn't see the anonymous subject's lock")
    func namedSubjectIgnoresAnonymousLock() {
        let flag = FeatureFlag("limit", default: 0)
        let vendor = StaticVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        let expected = FlagEvaluation(value: 2, reason: .resolved(by: "StaticVendor"))

        sut.lock(flag)
        vendor.updateValue(.int(2), forKey: "limit")
        let actual = sut.evaluation(of: flag, in: EvaluationContext(targetingKey: "user-1"))

        #expect(actual == expected)
    }

    @Test("Unlocking all for a context ends every lock of its subject and leaves every other subject's")
    func unlockAllEndsOneSubject() {
        let limit = FeatureFlag("limit", default: 0)
        let title = FeatureFlag("title", default: "")
        let first = EvaluationContext(targetingKey: "user-1")
        let second = EvaluationContext(targetingKey: "user-2")
        let vendor = StaticVendor(["limit": .int(1), "title": .string("Sale")])
        let sut = FlagClient(vendor: vendor)
        sut.lock(limit, in: first)
        sut.lock(title, in: first)
        sut.lock(limit, in: second)
        sut.lock(limit)
        vendor.updateValue(.int(2), forKey: "limit")
        vendor.updateValue(.string("Clearance"), forKey: "title")
        let expectedFirstLimit = FlagEvaluation(value: 2, reason: .resolved(by: "StaticVendor"))
        let expectedFirstTitle = FlagEvaluation(value: "Clearance", reason: .resolved(by: "StaticVendor"))
        let expectedOthers = FlagEvaluation(value: 1, reason: .locked)

        sut.unlockAll(in: first)
        let actualFirstLimit = sut.evaluation(of: limit, in: first)
        let actualFirstTitle = sut.evaluation(of: title, in: first)
        let actualSecond = sut.evaluation(of: limit, in: second)
        let actualAnonymous = sut.evaluation(of: limit)

        #expect(actualFirstLimit == expectedFirstLimit)
        #expect(actualFirstTitle == expectedFirstTitle)
        #expect(actualSecond == expectedOthers)
        #expect(actualAnonymous == expectedOthers)
    }

    @Test("Unlocking all for an anonymous context ends the anonymous subject's locks alone")
    func unlockAllAnonymous() {
        let flag = FeatureFlag("limit", default: 0)
        let named = EvaluationContext(targetingKey: "user-1")
        let vendor = StaticVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        sut.lock(flag)
        sut.lock(flag, in: named)
        vendor.updateValue(.int(2), forKey: "limit")
        let expectedAnonymous = FlagEvaluation(value: 2, reason: .resolved(by: "StaticVendor"))
        let expectedNamed = FlagEvaluation(value: 1, reason: .locked)

        sut.unlockAll(in: EvaluationContext())
        let actualAnonymous = sut.evaluation(of: flag)
        let actualNamed = sut.evaluation(of: flag, in: named)

        #expect(actualAnonymous == expectedAnonymous)
        #expect(actualNamed == expectedNamed)
    }

    @Test("A subject's stream emits its value when its own lock of the flag changes")
    func streamHearsOwnLock() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let context = EvaluationContext(targetingKey: "user-1")
        let vendor = StaticVendor(["limit": .int(1)])
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendor: vendor, locks: locks)
        let expected: Int? = 5
        var iterator = sut.values(of: flag, in: context).makeAsyncIterator()
        _ = try await iterator.next()

        locks.updateValue(.value(.int(5)), for: LockKey(flagKey: "limit", targetingKey: "user-1"))
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("Another subject's lock change of the flag doesn't evaluate a subject's stream again")
    func streamIgnoresOtherSubjectsLock() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let context = EvaluationContext(targetingKey: "user-1")
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(1))
        let overrides = MockOverrideStore()
        given(overrides)
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .value(forKey: .any).willReturn(nil)
        let lockChanges = PassthroughSubject<LockKey>()
        let locks = MockLockStore()
        given(locks)
            .changes.willReturn(lockChanges.eraseToAnyAsyncSequence())
            .value(for: .any).willReturn(nil)
        let breakers = MockCircuitBreakerStore()
        given(breakers).changes.willReturn([String]().async.eraseToAnyAsyncSequence())
        let sut = FlagClient(vendor: vendor, overrides: overrides, locks: locks, breakers: breakers)
        var iterator = sut.values(of: flag, in: context).makeAsyncIterator()
        _ = try await iterator.next()

        lockChanges.send(LockKey(flagKey: "limit", targetingKey: "user-2"))
        lockChanges.send(LockKey(flagKey: "limit"))
        lockChanges.send(completion: .finished)
        while try await iterator.next() != nil {}

        verify(vendor).resolve(.any, in: .any).called(.once)
        verify(locks).value(for: .any).called(.once)
    }

    @Test("Locking for a subject reports its lock key to the store's listeners")
    func lockReportsSubjectKey() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]), locks: locks)
        let expected: LockKey? = LockKey(flagKey: "limit", targetingKey: "user-1")
        var iterator = locks.changes.makeAsyncIterator()

        sut.lock(flag, in: EvaluationContext(targetingKey: "user-1"))
        let actual = try await iterator.next()

        #expect(actual == expected)
    }
}
