// Each test is self-contained: it builds its own values and states its own expectations, so it
// can be copied into another file and still run. Nothing here is shared but the imports.

import FeatureFlags
import ExperimentationServiceTestSupport
import PropertyBased
import Testing

@Suite("FlagValueConvertible: each type written as a FlagValue", .timeLimit(.minutes(1)))
struct FlagValueEncodingTests {
    @Test("Bool, String, Int and Double are written as their own cases")
    func scalars() {
        let expected: [FlagValue] = [.bool(true), .string("dark"), .int(-3), .double(2.5)]

        let actual = [true.flagValue, "dark".flagValue, (-3).flagValue, 2.5.flagValue]

        #expect(actual == expected)
    }

    @Test("A Double that JSON can't write is still written as a double")
    func nonFiniteDouble() {
        let actual = Double.infinity.flagValue

        #expect(actual == .double(.infinity))
    }

    @Test("A FlagValue is written as itself and read as itself")
    func flagValueIdentity() {
        let expected = FlagValue.list([.null, .structure(["a": .int(1)])])

        let actual = FlagValue(flagValue: expected).flagValue

        #expect(actual == expected)
    }

    @Test("A Codable enum is written as its raw value")
    func codableEnum() throws {
        enum Theme: String, Codable, FlagValueConvertible { case light, dark }
        let expected = FlagValue.string("dark")

        let actual = try Theme.dark.flagValue

        #expect(actual == expected)
    }

    @Test("A Codable struct holding NaN throws TypeMismatch")
    func unwritableStruct() {
        struct Ratio: Codable, FlagValueConvertible {
            let value: Double
        }

        #expect(throws: TypeMismatch.self) {
            try Ratio(value: .nan).flagValue
        }
    }

    @Test("A Codable value written as a FlagValue reads back as itself", .tags(.randomized))
    func codableRoundTrip() async {
        struct Banner: Codable, Hashable, FlagValueConvertible {
            let title: String
            let count: Int
            let isOn: Bool
        }
        let banner = zip(Gen.letterOrNumber.string(of: 0 ... 8), Gen.int(in: -1000 ... 1000), Gen.bool())
            .map { Banner(title: $0, count: $1, isOn: $2) }
        await propertyCheck(count: 200, input: banner) { banner in
            let expected = banner

            let actual = try? Banner(flagValue: try banner.flagValue)

            #expect(actual == expected)
        }
    }
}
