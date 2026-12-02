// Each test is self-contained; see FlagClientTests.swift. No test sleeps: a stream's first element
// is requested before the vendor, an override or a lock changes, which subscribes the stream to
// all of them and the breakers. A stream ends only when all four end, so a test that counts what a
// stream emits ends the vendor's changes itself and gives the client stores whose changes end.

import Afluent
import FeatureFlags
import Mockable
import Testing

@Suite("FlagClient: locks", .timeLimit(.minutes(1)))
struct FlagClientLockTests {
    @Test("A locked flag keeps its value after the vendor's value changes, for reason locked")
    func lockedValueHeld() {
        let flag = FeatureFlag("limit", default: 0)
        let vendor = StaticVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        let expected = FlagEvaluation(value: 1, reason: .locked)

        sut.lock(flag)
        vendor.updateValue(.int(2), forKey: "limit")
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("Locking returns the flag's value and stores the vendor's answer under the flag's key")
    func lockReturnsAndStores() {
        let flag = FeatureFlag("limit", default: 0)
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]), locks: locks)
        let expected = 1
        let expectedStored: LockedValue? = .value(.int(1))

        let actual = sut.lock(flag)

        #expect(actual == expected)
        #expect(locks.value(for: LockKey(flagKey: "limit")) == expectedStored)
    }

    @Test("Unlocking gives the flag the vendor's current value again")
    func unlockRestoresVendorValue() {
        let flag = FeatureFlag("limit", default: 0)
        let vendor = StaticVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        sut.lock(flag)
        vendor.updateValue(.int(2), forKey: "limit")
        let expected = FlagEvaluation(value: 2, reason: .resolved(by: "StaticVendor"))

        sut.unlock(flag)
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("Unlocking emits the vendor's current value on the flag's stream")
    func unlockEmits() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let vendor = StaticVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        sut.lock(flag)
        vendor.updateValue(.int(2), forKey: "limit")
        let expectedInitial: Int? = 1
        let expectedUnlocked: Int? = 2
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        sut.unlock(flag)
        let actualUnlocked = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualUnlocked == expectedUnlocked)
    }

    @Test("An override wins over a locked value, for reason override")
    func overrideWinsOverLock() throws {
        let flag = FeatureFlag("limit", default: 0)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]))
        sut.lock(flag)
        let expected = FlagEvaluation(value: 5, reason: .override)

        try sut.setOverride(.int(5), for: flag)
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("Removing an override set over a lock gives the flag its locked value again")
    func removedOverrideRestoresLock() throws {
        let flag = FeatureFlag("limit", default: 0)
        let vendor = StaticVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        sut.lock(flag)
        try sut.setOverride(.int(5), for: flag)
        vendor.updateValue(.int(2), forKey: "limit")
        let expected = FlagEvaluation(value: 1, reason: .locked)

        sut.removeOverride(for: flag)
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("Locking an overridden flag returns the override but locks the vendor's answer")
    func lockSkipsOverride() {
        let flag = FeatureFlag("limit", default: 0)
        let locks = InMemoryLockStore()
        let sut = FlagClient(
            vendor: StaticVendor(["limit": .int(1)]),
            overrides: InMemoryOverrideStore(["limit": .int(5)]),
            locks: locks
        )
        let expected = 5
        let expectedStored: LockedValue? = .value(.int(1))

        let actual = sut.lock(flag)

        #expect(actual == expected)
        #expect(locks.value(for: LockKey(flagKey: "limit")) == expectedStored)
    }

    @Test("A flag never locked follows the vendor's changes")
    func unlockedFollowsVendor() {
        let flag = FeatureFlag("limit", default: 0)
        let other = FeatureFlag("other", default: 0)
        let vendor = StaticVendor(["limit": .int(1), "other": .int(1)])
        let sut = FlagClient(vendor: vendor)
        sut.lock(other)
        let expected = FlagEvaluation(value: 2, reason: .resolved(by: "StaticVendor"))

        vendor.updateValue(.int(2), forKey: "limit")
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A locked flag doesn't ask the vendor")
    func lockSkipsVendor() {
        let flag = FeatureFlag("new-checkout", default: false)
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(.bool(false))
        let sut = FlagClient(vendor: vendor, locks: InMemoryLockStore([LockKey(flagKey: "new-checkout"): .value(.bool(true))]))
        let expected = FlagEvaluation(value: true, reason: .locked)

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
        verify(vendor).resolve(.any, in: .any).called(.never)
    }

    @Test("A flag locked at its default has its default value, for reason locked")
    func lockedAtDefault() {
        let flag = FeatureFlag("limit", default: 7)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]), locks: InMemoryLockStore([LockKey(flagKey: "limit"): .default]))
        let expected = FlagEvaluation(value: 7, reason: .locked)

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("Locking a flag the vendor has no answer for locks its default, which a later answer doesn't change")
    func lockWithoutAnswerLocksDefault() {
        let flag = FeatureFlag("limit", default: 7)
        let vendor = StaticVendor([:])
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendor: vendor, locks: locks)
        let expectedLocked = 7
        let expectedStored: LockedValue? = .default
        let expected = FlagEvaluation(value: 7, reason: .locked)

        let actualLocked = sut.lock(flag)
        vendor.updateValue(.int(1), forKey: "limit")
        let actual = sut.evaluation(of: flag)

        #expect(actualLocked == expectedLocked)
        #expect(locks.value(for: LockKey(flagKey: "limit")) == expectedStored)
        #expect(actual == expected)
    }

    @Test("Locking a flag whose vendor throws locks its default")
    func lockWhenVendorThrowsLocksDefault() {
        let flag = FeatureFlag("limit", default: 7)
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willThrow(VendorError.failed)
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendor: vendor, locks: locks)
        let expectedStored: LockedValue? = .default
        let expected = FlagEvaluation(value: 7, reason: .locked)

        sut.lock(flag)
        let actual = sut.evaluation(of: flag)

        #expect(locks.value(for: LockKey(flagKey: "limit")) == expectedStored)
        #expect(actual == expected)
    }

    @Test("Locking a flag whose vendor answers with a value of another type locks its default")
    func lockMismatchedAnswerLocksDefault() {
        let flag = FeatureFlag("new-checkout", default: false)
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .string("yes")]), locks: locks)
        let expectedStored: LockedValue? = .default

        sut.lock(flag)
        let actual = locks.value(for: LockKey(flagKey: "new-checkout"))

        #expect(actual == expectedStored)
    }

    @Test("Locking a flag already locked keeps the value it was locked at")
    func lockTwiceKeepsFirst() {
        let flag = FeatureFlag("limit", default: 0)
        let vendor = StaticVendor(["limit": .int(1)])
        let locks = InMemoryLockStore()
        let sut = FlagClient(vendor: vendor, locks: locks)
        sut.lock(flag)
        vendor.updateValue(.int(2), forKey: "limit")
        let expected = 1
        let expectedStored: LockedValue? = .value(.int(1))

        let actual = sut.lock(flag)

        #expect(actual == expected)
        #expect(locks.value(for: LockKey(flagKey: "limit")) == expectedStored)
    }

    @Test("Locking asks the vendor for the flag's key in the context it is given, once")
    func lockResolvesInContext() {
        let flag = FeatureFlag("limit", default: 0)
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(.int(1))
        let sut = FlagClient(vendor: vendor)

        sut.lock(flag, in: context)

        verify(vendor).resolve(.value("limit"), in: .value(context)).called(.once)
    }

    @Test("Without a context, locking resolves the flag for an anonymous one with no attributes")
    func lockResolvesInDefaultContext() {
        let flag = FeatureFlag("limit", default: 0)
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(.int(1))
        let sut = FlagClient(vendor: vendor)
        let expected = EvaluationContext(targetingKey: nil, attributes: [:])

        sut.lock(flag)

        verify(vendor).resolve(.value("limit"), in: .value(expected)).called(.once)
    }

    @Test("Unlocking a flag never locked leaves the flag and the other locks as they were")
    func unlockNeverLocked() {
        let flag = FeatureFlag("new-checkout", default: false)
        let locks = InMemoryLockStore([LockKey(flagKey: "limit"): .value(.int(1))])
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]), locks: locks)
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))
        let expectedStored: LockedValue? = .value(.int(1))

        sut.unlock(flag)
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
        #expect(locks.value(for: LockKey(flagKey: "limit")) == expectedStored)
        #expect(locks.value(for: LockKey(flagKey: "new-checkout")) == nil)
    }

    @Test("Unlocking one flag leaves the others' locks")
    func unlockOne() {
        let checkout = FeatureFlag("new-checkout", default: false)
        let limit = FeatureFlag("limit", default: 0)
        let sut = FlagClient(
            vendor: StaticVendor([:]),
            locks: InMemoryLockStore([LockKey(flagKey: "new-checkout"): .value(.bool(true)), LockKey(flagKey: "limit"): .value(.int(5))])
        )
        let expected = FlagEvaluation(value: 5, reason: .locked)

        sut.unlock(checkout)
        let actual = sut.evaluation(of: limit)

        #expect(actual == expected)
    }

    @Test("A stored lock the flag's type can't hold is ignored, and the vendor answers")
    func mismatchedLockIgnored() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true)]),
            locks: InMemoryLockStore([LockKey(flagKey: "new-checkout"): .value(.string("yes"))])
        )
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("Locking a flag whose stored lock its type can't hold locks it again")
    func lockReplacesMismatchedLock() {
        let flag = FeatureFlag("new-checkout", default: false)
        let locks = InMemoryLockStore([LockKey(flagKey: "new-checkout"): .value(.string("yes"))])
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]), locks: locks)
        let expectedStored: LockedValue? = .value(.bool(true))

        sut.lock(flag)
        let actual = locks.value(for: LockKey(flagKey: "new-checkout"))

        #expect(actual == expectedStored)
    }

    @Test("A lock of another flag leaves the vendor's value")
    func otherFlagsLock() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true)]),
            locks: InMemoryLockStore([LockKey(flagKey: "other"): .value(.bool(false))])
        )
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A client made without locks has an empty store, so the vendor answers")
    func defaultStoreIsEmpty() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A locked flag's stream emits nothing when the vendor's value changes")
    func lockedStreamIgnoresVendor() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.int(2))
        let overrides = MockOverrideStore()
        given(overrides)
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .value(forKey: .any).willReturn(nil)
        let locks = MockLockStore()
        given(locks)
            .changes.willReturn([LockKey]().async.eraseToAnyAsyncSequence())
            .value(for: .any).willReturn(.value(.int(1)))
        let breakers = MockCircuitBreakerStore()
        given(breakers).changes.willReturn([String]().async.eraseToAnyAsyncSequence())
        let sut = FlagClient(vendor: vendor, overrides: overrides, locks: locks, breakers: breakers)
        let expectedInitial: Int? = 1
        let expected = [Int]()
        var iterator = sut.values(of: flag).makeAsyncIterator()
        let actualInitial = try await iterator.next()

        changes.send("limit")
        changes.send("limit")
        changes.send(completion: .finished)
        var actual = [Int]()
        while let value = try await iterator.next() {
            actual.append(value)
        }

        #expect(actualInitial == expectedInitial)
        #expect(actual == expected)
        verify(vendor).resolve(.any, in: .any).called(.never)
    }

    @Test("The stream throws the error the locks' changes fail with")
    func lockChangesFailureIsThrown() async throws {
        struct ChangesFailed: Error {}
        let flag = FeatureFlag("limit", default: 0)
        let changes = PassthroughSubject<LockKey>()
        let locks = MockLockStore()
        given(locks)
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .value(for: .any).willReturn(nil)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]), locks: locks)
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send(completion: .failure(ChangesFailed()))

        await #expect(throws: ChangesFailed.self) { try await iterator.next() }
    }
}
