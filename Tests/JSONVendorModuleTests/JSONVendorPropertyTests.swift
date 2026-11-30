// Property tests against a naive reference: the dictionary the document was encoded from, and a
// set comparison of two of them. Each test is self-contained; see JSONVendorTests.swift.

import ExperimentationServiceTestSupport
import FeatureFlags
import Foundation
import JSONVendorModule
import PropertyBased
import Testing

@Suite("JSONVendor: properties", .timeLimit(.minutes(1)))
struct JSONVendorPropertyTests {
    @Test("Encoded values load back into a JSON vendor as they were", .tags(.randomized))
    func roundTrip() async {
        // Doubles get a fraction (n + 0.5), since JSON writes a whole double as an int.
        let leaf = Gen.oneOf(
            Gen.always(FlagValue.null),
            Gen.bool().map(FlagValue.bool),
            Gen.int(in: -1_000_000 ... 1_000_000).map(FlagValue.int),
            Gen.int(in: -1_000_000 ... 1_000_000).map { FlagValue.double(Double($0) + 0.5) },
            Gen.lowercaseLetter.string(of: 0 ... 6).map(FlagValue.string)
        )
        let key = Gen.lowercaseLetter.string(of: 0 ... 4)
        let value = Gen.oneOf(
            leaf,
            leaf.array(of: 0 ... 3).map(FlagValue.list),
            zip(key, leaf).dictionary(ofAtMost: 0 ... 3).map(FlagValue.structure)
        )
        let documents = zip(key, value).dictionary(ofAtMost: 0 ... 6)
        await propertyCheck(count: 300, input: documents) { values in
            let expected = values

            let actual = try JSONVendor(JSONEncoder().encode(values)).values

            #expect(actual == expected)
        }
    }

    @Test("A reload reports exactly the keys whose values differ, sorted", .tags(.randomized))
    func reloadReportsDifference() async {
        let key = Gen.element(of: ["a", "b", "c", "d", "e"]).map { $0! }
        let value = Gen.oneOf(
            Gen.int(in: 0 ... 2).map(FlagValue.int),
            Gen.bool().map(FlagValue.bool)
        )
        let documents = zip(key, value).dictionary(ofAtMost: 0 ... 5)
        await propertyCheck(count: 300, input: documents, documents) { old, new in
            // Naive: every key of either document, kept when the two disagree, then a marker key
            // only the second reload changes, which no generated key equals.
            let expected = Set(old.keys).union(new.keys).sorted().filter { old[$0] != new[$0] } + ["marker"]
            var initial = old
            initial["marker"] = .int(0)
            var unmarked = new
            unmarked["marker"] = .int(0)
            var marked = new
            marked["marker"] = .int(1)
            let sut = try JSONVendor(JSONEncoder().encode(initial))
            let document = try JSONEncoder().encode(unmarked)
            let markedDocument = try JSONEncoder().encode(marked)
            var iterator = sut.changes.makeAsyncIterator()

            try sut.reload(document)
            try sut.reload(markedDocument)
            var actual = [String]()
            while let changed = try await iterator.next() {
                actual.append(changed)
                if changed == "marker" { break }
            }

            #expect(actual == expected)
        }
    }
}
