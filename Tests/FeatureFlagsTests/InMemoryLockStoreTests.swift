// Each test is self-contained; see FlagClientTests.swift. No test sleeps: each makes its iterator
// over `changes`, which subscribes it, before changing the store.

import FeatureFlags
import Testing

@Suite("InMemoryLockStore", .timeLimit(.minutes(1)))
struct InMemoryLockStoreTests {
    @Test("A new store holds the locks it is given, and nothing else")
    func initialLocks() {
        let sut = InMemoryLockStore([LockKey(flagKey: "limit"): .value(.int(1))])
        let expected: LockedValue? = .value(.int(1))

        let actual = sut.value(for: LockKey(flagKey: "limit"))

        #expect(actual == expected)
        #expect(sut.value(for: LockKey(flagKey: "title")) == nil)
    }

    @Test("A new store holds each subject's locks under its own targeting key")
    func initialLocksBySubject() {
        let sut = InMemoryLockStore([
            LockKey(flagKey: "limit", targetingKey: "user-1"): .value(.int(1)),
            LockKey(flagKey: "limit", targetingKey: "user-2"): .value(.int(2)),
            LockKey(flagKey: "title", targetingKey: "user-1"): .default
        ])
        let expectedFirst: LockedValue? = .value(.int(1))
        let expectedSecond: LockedValue? = .value(.int(2))
        let expectedTitle: LockedValue? = .default

        let actualFirst = sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-1"))
        let actualSecond = sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-2"))
        let actualTitle = sut.value(for: LockKey(flagKey: "title", targetingKey: "user-1"))

        #expect(actualFirst == expectedFirst)
        #expect(actualSecond == expectedSecond)
        #expect(actualTitle == expectedTitle)
        #expect(sut.value(for: LockKey(flagKey: "limit")) == nil)
        #expect(sut.value(for: LockKey(flagKey: "title", targetingKey: "user-2")) == nil)
    }

    @Test("A store made without locks holds none")
    func emptyByDefault() {
        let sut = InMemoryLockStore()

        let actual = sut.value(for: LockKey(flagKey: "limit"))

        #expect(actual == nil)
    }

    @Test("A key made without a targeting key is the anonymous subject's")
    func anonymousByDefault() {
        let sut = LockKey(flagKey: "limit")
        let expected: String? = nil

        let actual = sut.targetingKey

        #expect(actual == expected)
        #expect(sut.flagKey == "limit")
    }

    @Test("Updating a key holds the new lock")
    func updateValue() {
        let sut = InMemoryLockStore([LockKey(flagKey: "limit"): .value(.int(1))])
        let expected: LockedValue? = .default

        sut.updateValue(.default, for: LockKey(flagKey: "limit"))
        let actual = sut.value(for: LockKey(flagKey: "limit"))

        #expect(actual == expected)
    }

    @Test("Updating one subject's lock leaves another subject's lock of the same flag")
    func updateOneSubject() {
        let sut = InMemoryLockStore([LockKey(flagKey: "limit", targetingKey: "user-2"): .value(.int(2))])
        let expectedFirst: LockedValue? = .value(.int(1))
        let expectedSecond: LockedValue? = .value(.int(2))

        sut.updateValue(.value(.int(1)), for: LockKey(flagKey: "limit", targetingKey: "user-1"))
        let actualFirst = sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-1"))
        let actualSecond = sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-2"))

        #expect(actualFirst == expectedFirst)
        #expect(actualSecond == expectedSecond)
        #expect(sut.value(for: LockKey(flagKey: "limit")) == nil)
    }

    @Test("Removing a key drops its lock and leaves the others")
    func removeValue() {
        let sut = InMemoryLockStore([LockKey(flagKey: "limit"): .value(.int(1)), LockKey(flagKey: "title"): .default])
        let expected: LockedValue? = .default

        sut.removeValue(for: LockKey(flagKey: "limit"))
        let actual = sut.value(for: LockKey(flagKey: "title"))

        #expect(sut.value(for: LockKey(flagKey: "limit")) == nil)
        #expect(actual == expected)
    }

    @Test("Removing one subject's lock leaves another subject's lock of the same flag")
    func removeOneSubject() {
        let sut = InMemoryLockStore([
            LockKey(flagKey: "limit", targetingKey: "user-1"): .value(.int(1)),
            LockKey(flagKey: "limit", targetingKey: "user-2"): .value(.int(2))
        ])
        let expected: LockedValue? = .value(.int(2))

        sut.removeValue(for: LockKey(flagKey: "limit", targetingKey: "user-1"))
        let actual = sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-2"))

        #expect(sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-1")) == nil)
        #expect(actual == expected)
    }

    @Test("A subject's last lock removed, locking it again holds the new lock")
    func relockAfterLastRemoved() {
        let sut = InMemoryLockStore([LockKey(flagKey: "limit", targetingKey: "user-1"): .value(.int(1))])
        let expected: LockedValue? = .value(.int(3))

        sut.removeValue(for: LockKey(flagKey: "limit", targetingKey: "user-1"))
        sut.updateValue(.value(.int(3)), for: LockKey(flagKey: "limit", targetingKey: "user-1"))
        let actual = sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-1"))

        #expect(actual == expected)
    }

    @Test("Removing a subject's locks drops each of them and leaves every other subject's")
    func removeAllForSubject() {
        let sut = InMemoryLockStore([
            LockKey(flagKey: "limit", targetingKey: "user-1"): .value(.int(1)),
            LockKey(flagKey: "title", targetingKey: "user-1"): .default,
            LockKey(flagKey: "limit", targetingKey: "user-2"): .value(.int(2)),
            LockKey(flagKey: "limit"): .value(.int(3))
        ])
        let expectedSecond: LockedValue? = .value(.int(2))
        let expectedAnonymous: LockedValue? = .value(.int(3))

        sut.removeAll(forTargetingKey: "user-1")
        let actualSecond = sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-2"))
        let actualAnonymous = sut.value(for: LockKey(flagKey: "limit"))

        #expect(sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-1")) == nil)
        #expect(sut.value(for: LockKey(flagKey: "title", targetingKey: "user-1")) == nil)
        #expect(actualSecond == expectedSecond)
        #expect(actualAnonymous == expectedAnonymous)
    }

    @Test("Removing the anonymous subject's locks leaves every named subject's")
    func removeAllForAnonymous() {
        let sut = InMemoryLockStore([
            LockKey(flagKey: "limit"): .value(.int(3)),
            LockKey(flagKey: "limit", targetingKey: "user-1"): .value(.int(1))
        ])
        let expected: LockedValue? = .value(.int(1))

        sut.removeAll(forTargetingKey: nil)
        let actual = sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-1"))

        #expect(sut.value(for: LockKey(flagKey: "limit")) == nil)
        #expect(actual == expected)
    }

    @Test("Removing all drops every lock of every subject")
    func removeAll() {
        let sut = InMemoryLockStore([
            LockKey(flagKey: "limit"): .value(.int(1)),
            LockKey(flagKey: "title"): .default,
            LockKey(flagKey: "limit", targetingKey: "user-1"): .value(.int(2))
        ])

        sut.removeAll()

        #expect(sut.value(for: LockKey(flagKey: "limit")) == nil)
        #expect(sut.value(for: LockKey(flagKey: "title")) == nil)
        #expect(sut.value(for: LockKey(flagKey: "limit", targetingKey: "user-1")) == nil)
    }

    @Test("Every update and removal reports its key through changes, in order")
    func changesReportKeys() async throws {
        let sut = InMemoryLockStore()
        let expected: [LockKey?] = [
            LockKey(flagKey: "limit", targetingKey: "user-1"),
            LockKey(flagKey: "title"),
            LockKey(flagKey: "limit", targetingKey: "user-1")
        ]
        var iterator = sut.changes.makeAsyncIterator()

        sut.updateValue(.value(.int(2)), for: LockKey(flagKey: "limit", targetingKey: "user-1"))
        sut.updateValue(.default, for: LockKey(flagKey: "title"))
        sut.removeValue(for: LockKey(flagKey: "limit", targetingKey: "user-1"))
        let actual = [try await iterator.next(), try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("Removing a subject's locks reports each key it removed through changes, in order of flag key")
    func removeAllForSubjectReportsKeys() async throws {
        let sut = InMemoryLockStore([
            LockKey(flagKey: "title", targetingKey: "user-1"): .default,
            LockKey(flagKey: "limit", targetingKey: "user-1"): .value(.int(1)),
            LockKey(flagKey: "limit", targetingKey: "user-2"): .value(.int(2))
        ])
        let expected: [LockKey?] = [
            LockKey(flagKey: "limit", targetingKey: "user-1"),
            LockKey(flagKey: "title", targetingKey: "user-1"),
            LockKey(flagKey: "marker")
        ]
        var iterator = sut.changes.makeAsyncIterator()

        sut.removeAll(forTargetingKey: "user-1")
        sut.updateValue(.default, for: LockKey(flagKey: "marker"))
        let actual = [try await iterator.next(), try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("Removing the locks of a subject with none reports nothing")
    func removeAllForSubjectWithNoneReportsNothing() async throws {
        let sut = InMemoryLockStore([LockKey(flagKey: "limit", targetingKey: "user-2"): .value(.int(2))])
        let expected: LockKey? = LockKey(flagKey: "marker")
        var iterator = sut.changes.makeAsyncIterator()

        sut.removeAll(forTargetingKey: "user-1")
        sut.updateValue(.default, for: LockKey(flagKey: "marker"))
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("Removing all reports each key it removed: the anonymous subject's, then each subject's by targeting key, each by flag key")
    func removeAllReportsKeys() async throws {
        let sut = InMemoryLockStore([
            LockKey(flagKey: "title", targetingKey: "user-2"): .default,
            LockKey(flagKey: "title"): .default,
            LockKey(flagKey: "limit", targetingKey: "user-1"): .value(.int(1)),
            LockKey(flagKey: "limit", targetingKey: "user-2"): .value(.int(1)),
            LockKey(flagKey: "limit"): .value(.int(1)),
            LockKey(flagKey: "new-checkout", targetingKey: "user-1"): .value(.bool(true))
        ])
        let expected: [LockKey?] = [
            LockKey(flagKey: "limit"),
            LockKey(flagKey: "title"),
            LockKey(flagKey: "limit", targetingKey: "user-1"),
            LockKey(flagKey: "new-checkout", targetingKey: "user-1"),
            LockKey(flagKey: "limit", targetingKey: "user-2"),
            LockKey(flagKey: "title", targetingKey: "user-2")
        ]
        var iterator = sut.changes.makeAsyncIterator()

        sut.removeAll()
        var actual = [LockKey?]()
        for _ in expected {
            actual.append(try await iterator.next())
        }

        #expect(actual == expected)
    }

    @Test("Removing all from an empty store reports nothing")
    func removeAllEmptyReportsNothing() async throws {
        let sut = InMemoryLockStore()
        let expected: LockKey? = LockKey(flagKey: "limit")
        var iterator = sut.changes.makeAsyncIterator()

        sut.removeAll()
        sut.updateValue(.default, for: LockKey(flagKey: "limit"))
        let actual = try await iterator.next()

        #expect(actual == expected)
    }
}
