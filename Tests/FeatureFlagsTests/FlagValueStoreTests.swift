// Each test is self-contained; see FlagClientTests.swift. No test sleeps: each makes its iterator
// over `changes`, which subscribes it, before changing the store. The diff tests end their read at
// a marker key that only the last change reports, so a missing key fails the comparison; the rest
// read a fixed count, and a missing key there fails at the suite's time limit.

import ExperimentationServiceTestSupport
import FeatureFlags
import PropertyBased
import Testing

@Suite("FlagValueStore", .timeLimit(.minutes(1)))
struct FlagValueStoreTests {
    @Test("A store made without values holds none")
    func emptyByDefault() {
        let expected: [String: FlagValue] = [:]

        let actual = FlagValueStore().values

        #expect(actual == expected)
    }

    @Test("A store holds the values it was made with, and answers each key with its value")
    func initialValues() {
        let sut = FlagValueStore(["limit": .int(3), "theme": .string("dark")])
        let expectedValues: [String: FlagValue] = ["limit": .int(3), "theme": .string("dark")]
        let expectedLimit: FlagValue? = .int(3)
        let expectedMissing: FlagValue? = nil

        let actualLimit = sut["limit"]
        let actualMissing = sut["ratio"]

        #expect(sut.values == expectedValues)
        #expect(actualLimit == expectedLimit)
        #expect(actualMissing == expectedMissing)
    }

    @Test("Updating a value holds it and returns the one it replaced")
    func updateValue() {
        let sut = FlagValueStore(["limit": .int(1)])
        let expectedPrevious: FlagValue? = .int(1)
        let expectedValues: [String: FlagValue] = ["limit": .int(2)]

        let actual = sut.updateValue(.int(2), forKey: "limit")

        #expect(actual == expectedPrevious)
        #expect(sut.values == expectedValues)
    }

    @Test("Removing a value drops it and returns it")
    func removeValue() {
        let sut = FlagValueStore(["limit": .int(1), "theme": .string("dark")])
        let expectedPrevious: FlagValue? = .int(1)
        let expectedValues: [String: FlagValue] = ["theme": .string("dark")]

        let actual = sut.removeValue(forKey: "limit")

        #expect(actual == expectedPrevious)
        #expect(sut.values == expectedValues)
    }

    @Test("Update and removal report their key, even when the value doesn't change")
    func updateAndRemoveReportKey() async throws {
        let sut = FlagValueStore(["limit": .int(1)])
        let expected: [String?] = ["limit", "limit", "theme", "limit", "limit"]
        var iterator = sut.changes.makeAsyncIterator()

        sut.updateValue(.int(2), forKey: "limit")
        sut.updateValue(.int(2), forKey: "limit")
        sut.updateValue(.string("dark"), forKey: "theme")
        sut.removeValue(forKey: "limit")
        sut.removeValue(forKey: "limit")
        let actual = [
            try await iterator.next(), try await iterator.next(), try await iterator.next(),
            try await iterator.next(), try await iterator.next()
        ]

        #expect(actual == expected)
    }

    @Test("Replacing values holds the new ones and reports added, changed and removed keys, sorted")
    func replaceReportsChangedKeysSorted() async throws {
        let sut = FlagValueStore(["limit": .int(3), "theme": .string("dark"), "same": .bool(true), "gone": .int(1)])
        let newValues: [String: FlagValue] = ["limit": .int(4), "theme": .string("light"), "same": .bool(true), "added": .null]
        let expectedReturned = ["added", "gone", "limit", "theme"]
        let expectedReported: [String] = ["added", "gone", "limit", "theme", "marker"]
        let expectedValues: [String: FlagValue] = [
            "limit": .int(4), "theme": .string("light"), "same": .bool(true), "added": .null, "marker": .int(0)
        ]
        var iterator = sut.changes.makeAsyncIterator()

        let actualReturned = sut.replaceValues(with: newValues)
        sut.updateValue(.int(0), forKey: "marker")
        var actualReported = [String]()
        while let key = try await iterator.next() {
            actualReported.append(key)
            if key == "marker" { break }
        }

        #expect(actualReturned == expectedReturned)
        #expect(actualReported == expectedReported)
        #expect(sut.values == expectedValues)
    }

    @Test("Replacing values with the same values reports nothing")
    func identicalReplacementReportsNothing() async throws {
        let values: [String: FlagValue] = ["limit": .int(3), "theme": .string("dark")]
        let sut = FlagValueStore(values)
        let expectedReturned: [String] = []
        let expectedReported: [String?] = ["marker"]
        var iterator = sut.changes.makeAsyncIterator()

        let actualReturned = sut.replaceValues(with: values)
        sut.updateValue(.int(0), forKey: "marker")
        let actualReported = [try await iterator.next()]

        #expect(actualReturned == expectedReturned)
        #expect(actualReported == expectedReported)
    }

    @Test("Replacing an empty store's values with none reports nothing")
    func emptyReplacementReportsNothing() {
        let sut = FlagValueStore()
        let expected: [String] = []

        let actual = sut.replaceValues(with: [:])

        #expect(actual == expected)
    }

    @Test("A listener hears only the changes made after it subscribed")
    func listenerMissesEarlierChanges() async throws {
        let sut = FlagValueStore(["limit": .int(1)])
        let expected: [String?] = ["theme"]
        sut.updateValue(.int(2), forKey: "limit")
        sut.replaceValues(with: ["limit": .int(3)])
        var iterator = sut.changes.makeAsyncIterator()

        sut.updateValue(.string("dark"), forKey: "theme")
        let actual = [try await iterator.next()]

        #expect(actual == expected)
    }

    @Test("Every listener hears each change")
    func everyListenerHears() async throws {
        let sut = FlagValueStore()
        let expected: [String?] = ["limit", "limit"]
        var first = sut.changes.makeAsyncIterator()
        var second = sut.changes.makeAsyncIterator()

        sut.updateValue(.int(1), forKey: "limit")
        let actual = [try await first.next(), try await second.next()]

        #expect(actual == expected)
    }

    @Test("A released store's changes sequence ends, after the changes already sent")
    func changesEndOnRelease() async throws {
        var sut: FlagValueStore? = FlagValueStore(["limit": .int(1)])
        let expected: [String?] = ["limit", nil]
        var iterator = try #require(sut).changes.makeAsyncIterator()

        sut?.updateValue(.int(2), forKey: "limit")
        sut = nil
        let actual = [try await iterator.next(), try await iterator.next()]

        #expect(actual == expected)
    }
}

@Suite("FlagValueStore: properties", .timeLimit(.minutes(1)))
struct FlagValueStorePropertyTests {
    @Test("A replacement reports exactly the keys whose values differ, sorted", .tags(.randomized))
    func replaceReportsDifference() async {
        let key = Gen.element(of: ["a", "b", "c", "d", "e"]).map { $0! }
        let value = Gen.oneOf(
            Gen.int(in: 0 ... 2).map(FlagValue.int),
            Gen.bool().map(FlagValue.bool)
        )
        let dictionaries = zip(key, value).dictionary(ofAtMost: 0 ... 5)
        await propertyCheck(count: 300, input: dictionaries, dictionaries) { old, new in
            // Naive, and built apart from the store's union-then-filter: the old keys whose value
            // changed or went, plus the keys only the new values hold, then a marker key only the
            // last change reports, which no generated key equals.
            let changedOrRemoved = old.keys.filter { new[$0] != old[$0] }
            let added = new.keys.filter { old[$0] == nil }
            let expectedReturned = Set(changedOrRemoved + added).sorted()
            let expectedReported = expectedReturned + ["marker"]
            var expectedValues = new
            expectedValues["marker"] = .int(0)
            let sut = FlagValueStore(old)
            var iterator = sut.changes.makeAsyncIterator()

            let actualReturned = sut.replaceValues(with: new)
            sut.updateValue(.int(0), forKey: "marker")
            var actualReported = [String]()
            while let changed = try await iterator.next() {
                actualReported.append(changed)
                if changed == "marker" { break }
            }

            #expect(actualReturned == expectedReturned)
            #expect(actualReported == expectedReported)
            #expect(sut.values == expectedValues)
        }
    }
}
