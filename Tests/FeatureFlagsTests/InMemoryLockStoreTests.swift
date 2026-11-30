// Each test is self-contained; see FlagClientTests.swift. No test sleeps: each makes its iterator
// over `changes`, which subscribes it, before changing the store.

import FeatureFlags
import Testing

@Suite("InMemoryLockStore", .timeLimit(.minutes(1)))
struct InMemoryLockStoreTests {
    @Test("A new store holds the locks it is given, and nothing else")
    func initialLocks() {
        let sut = InMemoryLockStore(["limit": .value(.int(1))])
        let expected: LockedValue? = .value(.int(1))

        let actual = sut.value(forKey: "limit")

        #expect(actual == expected)
        #expect(sut.value(forKey: "title") == nil)
    }

    @Test("A store made without locks holds none")
    func emptyByDefault() {
        let sut = InMemoryLockStore()

        let actual = sut.value(forKey: "limit")

        #expect(actual == nil)
    }

    @Test("Updating a key holds the new lock")
    func updateValue() {
        let sut = InMemoryLockStore(["limit": .value(.int(1))])
        let expected: LockedValue? = .default

        sut.updateValue(.default, forKey: "limit")
        let actual = sut.value(forKey: "limit")

        #expect(actual == expected)
    }

    @Test("Removing a key drops its lock and leaves the others")
    func removeValue() {
        let sut = InMemoryLockStore(["limit": .value(.int(1)), "title": .default])
        let expected: LockedValue? = .default

        sut.removeValue(forKey: "limit")
        let actual = sut.value(forKey: "title")

        #expect(sut.value(forKey: "limit") == nil)
        #expect(actual == expected)
    }

    @Test("Removing all drops every lock")
    func removeAll() {
        let sut = InMemoryLockStore(["limit": .value(.int(1)), "title": .default])

        sut.removeAll()

        #expect(sut.value(forKey: "limit") == nil)
        #expect(sut.value(forKey: "title") == nil)
    }

    @Test("Every update and removal reports its key through changes, in order")
    func changesReportKeys() async throws {
        let sut = InMemoryLockStore()
        let expected: [String?] = ["limit", "title", "limit"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.updateValue(.value(.int(2)), forKey: "limit")
        sut.updateValue(.default, forKey: "title")
        sut.removeValue(forKey: "limit")
        let actual = [try await iterator.next(), try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("Removing all reports each key it removed through changes, in sorted order")
    func removeAllReportsKeys() async throws {
        let sut = InMemoryLockStore(["title": .default, "limit": .value(.int(1)), "new-checkout": .value(.bool(true))])
        let expected: [String?] = ["limit", "new-checkout", "title"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.removeAll()
        let actual = [try await iterator.next(), try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("Removing all from an empty store reports nothing")
    func removeAllEmptyReportsNothing() async throws {
        let sut = InMemoryLockStore()
        let expected: String? = "limit"
        var iterator = sut.changes.makeAsyncIterator()

        sut.removeAll()
        sut.updateValue(.default, forKey: "limit")
        let actual = try await iterator.next()

        #expect(actual == expected)
    }
}
