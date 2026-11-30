// Each test is self-contained; see FlagClientTests.swift. No test sleeps: each makes its iterator
// over `changes`, which subscribes it, before changing the store.

import FeatureFlags
import Testing

@Suite("InMemoryOverrideStore", .timeLimit(.minutes(1)))
struct InMemoryOverrideStoreTests {
    @Test("A new store holds the overrides it is given, and nothing else")
    func initialOverrides() {
        let sut = InMemoryOverrideStore(["limit": .int(1)])
        let expected: FlagValue? = .int(1)

        let actual = sut.value(forKey: "limit")

        #expect(actual == expected)
        #expect(sut.value(forKey: "title") == nil)
    }

    @Test("A store made without overrides holds none")
    func emptyByDefault() {
        let sut = InMemoryOverrideStore()

        let actual = sut.value(forKey: "limit")

        #expect(actual == nil)
    }

    @Test("Updating a key holds the new override")
    func updateValue() {
        let sut = InMemoryOverrideStore(["limit": .int(1)])
        let expected: FlagValue? = .int(2)

        sut.updateValue(.int(2), forKey: "limit")
        let actual = sut.value(forKey: "limit")

        #expect(actual == expected)
    }

    @Test("Removing a key drops its override and leaves the others")
    func removeValue() {
        let sut = InMemoryOverrideStore(["limit": .int(1), "title": .string("Hello")])
        let expected: FlagValue? = .string("Hello")

        sut.removeValue(forKey: "limit")
        let actual = sut.value(forKey: "title")

        #expect(sut.value(forKey: "limit") == nil)
        #expect(actual == expected)
    }

    @Test("Removing all drops every override")
    func removeAll() {
        let sut = InMemoryOverrideStore(["limit": .int(1), "title": .string("Hello")])

        sut.removeAll()

        #expect(sut.value(forKey: "limit") == nil)
        #expect(sut.value(forKey: "title") == nil)
    }

    @Test("Every update and removal reports its key through changes, in order")
    func changesReportKeys() async throws {
        let sut = InMemoryOverrideStore()
        let expected: [String?] = ["limit", "title", "limit"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.updateValue(.int(2), forKey: "limit")
        sut.updateValue(.string("Hello"), forKey: "title")
        sut.removeValue(forKey: "limit")
        let actual = [try await iterator.next(), try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("Removing all reports each key it removed through changes, in sorted order")
    func removeAllReportsKeys() async throws {
        let sut = InMemoryOverrideStore(["title": .string("Hello"), "limit": .int(1), "new-checkout": .bool(true)])
        let expected: [String?] = ["limit", "new-checkout", "title"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.removeAll()
        let actual = [try await iterator.next(), try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("Removing all from an empty store reports nothing")
    func removeAllEmptyReportsNothing() async throws {
        let sut = InMemoryOverrideStore()
        let expected: String? = "limit"
        var iterator = sut.changes.makeAsyncIterator()

        sut.removeAll()
        sut.updateValue(.int(1), forKey: "limit")
        let actual = try await iterator.next()

        #expect(actual == expected)
    }
}
