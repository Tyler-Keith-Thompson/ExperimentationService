// Each test is self-contained; see FlagClientTests.swift.

import FeatureFlags
import ExperimentationServiceTestSupport
import Foundation
import PropertyBased
import Testing

@Suite("FlagValue: Decodable")
struct FlagValueDecodableTests {
    @Test("Each JSON shape decodes as its case", arguments: [
        ("null", FlagValue.null),
        ("true", .bool(true)),
        ("false", .bool(false)),
        ("3", .int(3)),
        ("-7", .int(-7)),
        ("0", .int(0)),
        ("1.5", .double(1.5)),
        ("-0.25", .double(-0.25)),
        (#""dark""#, .string("dark")),
        (#""""#, .string("")),
        ("[]", .list([])),
        ("{}", .structure([:]))
    ])
    func eachShape(json: String, expected: FlagValue) throws {
        let input = Data(json.utf8)

        let actual = try JSONDecoder().decode(FlagValue.self, from: input)

        #expect(actual == expected)
    }

    @Test("A whole number written with a fraction or an exponent decodes as an int", arguments: [
        ("1.0", FlagValue.int(1)),
        ("3e2", .int(300)),
        ("-0.0", .int(0))
    ])
    func wholeNumbers(json: String, expected: FlagValue) throws {
        let input = Data(json.utf8)

        let actual = try JSONDecoder().decode(FlagValue.self, from: input)

        #expect(actual == expected)
    }

    @Test("Int's bounds decode as ints, and a whole number past them as a double", arguments: [
        ("\(Int.max)", FlagValue.int(.max)),
        ("\(Int.min)", .int(.min)),
        ("1e20", .double(1e20))
    ])
    func intBounds(json: String, expected: FlagValue) throws {
        let input = Data(json.utf8)

        let actual = try JSONDecoder().decode(FlagValue.self, from: input)

        #expect(actual == expected)
    }

    @Test("A list and a structure decode their elements, nested")
    func nested() throws {
        let input = Data(#"{"banner": {"title": "Sale", "tags": ["a", 2, 2.5, false, null, {}]}, "empty": []}"#.utf8)
        let expected = FlagValue.structure([
            "banner": .structure([
                "title": .string("Sale"),
                "tags": .list([.string("a"), .int(2), .double(2.5), .bool(false), .null, .structure([:])])
            ]),
            "empty": .list([])
        ])

        let actual = try JSONDecoder().decode(FlagValue.self, from: input)

        #expect(actual == expected)
    }

    @Test("A value that is no JSON shape throws DecodingError.dataCorrupted")
    func noShape() throws {
        // A property list's data is none of JSON's shapes; JSON itself has no such value.
        let input = try PropertyListEncoder().encode(["bytes": Data([1, 2])])

        func decode() throws {
            _ = try PropertyListDecoder().decode([String: FlagValue].self, from: input)
        }

        let error = #expect(throws: DecodingError.self, performing: decode)
        guard case .dataCorrupted = error else {
            Issue.record("Expected dataCorrupted, got \(String(describing: error))")
            return
        }
    }

    @Test("Encoding then decoding gives back the value, a double with a fraction included", .tags(.conformance))
    func roundTrip() throws {
        let input = FlagValue.structure([
            "flag": .bool(true),
            "limit": .int(-3),
            "ratio": .double(0.125),
            "theme": .string("dark"),
            "tiers": .list([.structure(["price": .double(9.5)]), .null, .list([])])
        ])
        let expected = input

        let actual = try JSONDecoder().decode(FlagValue.self, from: JSONEncoder().encode(input))

        #expect(actual == expected)
    }

    @Test("Any generated value round-trips through JSON", .tags(.randomized, .conformance))
    func roundTripProperty() async {
        // Doubles get a fraction (n + 0.5), since JSON writes a whole double as an int.
        let leaf = Gen.oneOf(
            Gen.always(FlagValue.null),
            Gen.bool().map(FlagValue.bool),
            Gen.int(in: -1_000_000 ... 1_000_000).map(FlagValue.int),
            Gen.int(in: -1_000_000 ... 1_000_000).map { FlagValue.double(Double($0) + 0.5) },
            Gen.lowercaseLetter.string(of: 0 ... 6).map(FlagValue.string)
        )
        let key = Gen.lowercaseLetter.string(of: 0 ... 4)
        let inner = Gen.oneOf(
            leaf,
            leaf.array(of: 0 ... 3).map(FlagValue.list),
            zip(key, leaf).dictionary(ofAtMost: 0 ... 3).map(FlagValue.structure)
        )
        let value = Gen.oneOf(
            inner,
            inner.array(of: 0 ... 3).map(FlagValue.list),
            zip(key, inner).dictionary(ofAtMost: 0 ... 3).map(FlagValue.structure)
        )
        await propertyCheck(count: 300, input: value) { input in
            let expected = input

            let actual = try JSONDecoder().decode(FlagValue.self, from: JSONEncoder().encode(input))

            #expect(actual == expected)
        }
    }
}
