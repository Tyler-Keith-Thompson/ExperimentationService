// Each test is self-contained; see FlagClientTests.swift.

import FeatureFlags
import ExperimentationServiceTestSupport
import Testing

@Suite("FlagValueConvertible: each type from each shape")
struct FlagValueConvertibleTests {
    private enum Theme: String, Codable, FlagValueConvertible {
        case light, dark
    }

    private struct Banner: Codable, Hashable, FlagValueConvertible {
        var title: String
        var priority: Int
        var tags: [String]
        var subtitle: String?
    }

    @Test("Bool takes only a bool", arguments: [
        (FlagValue.bool(true), true as Bool?),
        (.bool(false), false),
        (.int(1), nil),
        (.string("true"), nil),
        (.null, nil)
    ])
    func bool(input: FlagValue, expected: Bool?) {
        let actual = try? Bool(flagValue: input)

        #expect(actual == expected)
    }

    @Test("String takes only a string", arguments: [
        (FlagValue.string("on"), "on" as String?),
        (.string(""), ""),
        (.bool(true), nil),
        (.int(0), nil),
        (.list([.string("on")]), nil)
    ])
    func string(input: FlagValue, expected: String?) {
        let actual = try? String(flagValue: input)

        #expect(actual == expected)
    }

    @Test("Int takes only an int, to its bounds", arguments: [
        (FlagValue.int(0), 0 as Int?),
        (.int(Int.min), Int.min),
        (.int(Int.max), Int.max),
        (.double(1), nil),
        (.string("1"), nil)
    ])
    func int(input: FlagValue, expected: Int?) {
        let actual = try? Int(flagValue: input)

        #expect(actual == expected)
    }

    @Test("Double takes a double or an int", arguments: [
        (FlagValue.double(0.5), 0.5 as Double?),
        (.double(-0.0), -0.0),
        (.int(2), 2.0),
        (.bool(false), nil),
        (.string("0.5"), nil)
    ])
    func double(input: FlagValue, expected: Double?) {
        let actual = try? Double(flagValue: input)

        #expect(actual == expected)
    }

    @Test("A mismatched shape throws TypeMismatch")
    func throwsTypeMismatch() {
        let input = FlagValue.string("yes")

        #expect(throws: TypeMismatch()) {
            try Bool(flagValue: input)
        }
    }

    @Test("A Codable enum decodes from a string")
    func codableEnum() throws {
        let input = FlagValue.string("dark")
        let expected = Theme.dark

        let actual = try Theme(flagValue: input)

        #expect(actual == expected)
    }

    @Test("A Codable struct decodes from a structure, lists and nulls included", .tags(.fixture))
    func codableStruct() throws {
        let input = FlagValue.structure([
            "title": .string("Sale"),
            "priority": .int(2),
            "tags": .list([.string("a"), .string("b")]),
            "subtitle": .null
        ])
        let expected = Banner(title: "Sale", priority: 2, tags: ["a", "b"], subtitle: nil)

        let actual = try Banner(flagValue: input)

        #expect(actual == expected)
    }

    @Test("A Codable struct decodes nested structures and doubles")
    func codableNested() throws {
        struct Tier: Codable, Hashable {
            var price: Double
            var enabled: Bool
        }
        struct Pricing: Codable, Hashable, FlagValueConvertible {
            var tiers: [String: Tier]
        }
        let input = FlagValue.structure([
            "tiers": .structure([
                "pro": .structure(["price": .double(9.5), "enabled": .bool(true)])
            ])
        ])
        let expected = Pricing(tiers: ["pro": Tier(price: 9.5, enabled: true)])

        let actual = try Pricing(flagValue: input)

        #expect(actual == expected)
    }

    @Test("A Codable type throws TypeMismatch for a shape it can't decode", arguments: [
        FlagValue.string("sepia"),
        .int(1),
        .null,
        .structure(["title": .string("Sale")])
    ])
    func codableMismatch(input: FlagValue) {
        #expect(throws: TypeMismatch()) {
            try Theme(flagValue: input)
        }
        #expect(throws: TypeMismatch()) {
            try Banner(flagValue: input)
        }
    }

    @Test("A double JSON can't write throws TypeMismatch for a Codable type")
    func nonFiniteDouble() {
        struct Price: Codable, FlagValueConvertible {
            var price: Double
        }
        let input = FlagValue.structure(["price": .double(.infinity)])

        #expect(throws: TypeMismatch()) {
            try Price(flagValue: input)
        }
    }

    @Test("A Codable flag resolves through the client")
    func codableThroughClient() {
        let flag = FeatureFlag("theme", default: Theme.light)
        let sut = FlagClient(vendor: StaticVendor(["theme": .string("dark")]))
        let expected = FlagEvaluation(value: Theme.dark, reason: .resolved(by: "StaticVendor"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }
}
