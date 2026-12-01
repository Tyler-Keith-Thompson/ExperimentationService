// Each test is self-contained; see FlagClientTests.swift. No test sleeps: each makes its iterator
// over `changes`, which subscribes it, before updating the vendor.

import FeatureFlags
import Testing

@Suite("StaticVendor", .timeLimit(.minutes(1)))
struct StaticVendorTests {
    @Test("A static vendor made without a name is named StaticVendor")
    func defaultName() {
        let expected = "StaticVendor"

        let actual = StaticVendor([:]).name

        #expect(actual == expected)
    }

    @Test("A static vendor made with a name has that name")
    func givenName() {
        let expected = "bundled"

        let actual = StaticVendor([:], name: "bundled").name

        #expect(actual == expected)
    }

    @Test("Updating a key answers the new value and returns the old one")
    func updateValue() {
        let sut = StaticVendor(["limit": .int(1)])
        let expectedPrevious: FlagValue? = .int(1)
        let expectedValues: [String: FlagValue] = ["limit": .int(2)]
        let expectedAnswer: FlagValue? = .int(2)

        let actual = sut.updateValue(.int(2), forKey: "limit")

        #expect(actual == expectedPrevious)
        #expect(sut.values == expectedValues)
        #expect(sut.resolve("limit", in: EvaluationContext()) == expectedAnswer)
    }

    @Test("Updating a key the vendor had no value for adds it and returns nil")
    func updateNewKey() {
        let sut = StaticVendor([:])
        let expectedValues: [String: FlagValue] = ["limit": .int(2)]

        let actual = sut.updateValue(.int(2), forKey: "limit")

        #expect(actual == nil)
        #expect(sut.values == expectedValues)
    }

    @Test("Removing a key answers nil for it and returns its old value")
    func removeValue() {
        let sut = StaticVendor(["limit": .int(1), "title": .string("Hello")])
        let expectedPrevious: FlagValue? = .int(1)
        let expectedValues: [String: FlagValue] = ["title": .string("Hello")]
        let expectedAnswer: FlagValue? = nil

        let actual = sut.removeValue(forKey: "limit")

        #expect(actual == expectedPrevious)
        #expect(sut.values == expectedValues)
        #expect(sut.resolve("limit", in: EvaluationContext()) == expectedAnswer)
    }

    @Test("Removing a key the vendor has no value for returns nil and changes nothing")
    func removeMissingKey() {
        let sut = StaticVendor(["title": .string("Hello")])
        let expectedValues: [String: FlagValue] = ["title": .string("Hello")]

        let actual = sut.removeValue(forKey: "limit")

        #expect(actual == nil)
        #expect(sut.values == expectedValues)
    }

    @Test("Every update and removal reports its key through changes, in order")
    func changesReportKeys() async throws {
        let sut = StaticVendor(["limit": .int(1)])
        let expected: [String?] = ["limit", "title", "limit"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.updateValue(.int(2), forKey: "limit")
        sut.updateValue(.string("Hello"), forKey: "title")
        sut.removeValue(forKey: "limit")
        let actual = [try await iterator.next(), try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("A released vendor's changes sequence ends")
    func changesEndOnRelease() async throws {
        var sut: StaticVendor? = StaticVendor(["limit": .int(1)])
        let expected: String? = nil
        var iterator = try #require(sut).changes.makeAsyncIterator()

        sut = nil
        let actual = try await iterator.next()

        #expect(actual == expected)
    }
}
