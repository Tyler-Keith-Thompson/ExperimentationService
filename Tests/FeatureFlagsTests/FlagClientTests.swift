// Each test is self-contained: it builds its own values and states its own expectations, so it
// can be copied into another file and still run. Nothing here is shared but the imports.

import FeatureFlags
import Mockable
import Testing

@Suite("FlagClient: hand-worked cases")
struct FlagClientTests {
    @Test("A Bool flag the static vendor knows has the vendor's value")
    func resolvesBool() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A flag whose key the vendor doesn't know has its default value, for reason default")
    func missingKey() {
        let flag = FeatureFlag("new-checkout", default: true)
        let sut = FlagClient(vendor: StaticVendor(["other-flag": .bool(false)]))
        let expected = FlagEvaluation(value: true, reason: .default)

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A vendor with no values gives every flag its default value")
    func emptyVendor() {
        let flag = FeatureFlag("", default: "fallback")
        let sut = FlagClient(vendor: StaticVendor([:]))
        let expected = FlagEvaluation(value: "fallback", reason: .default)

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A vendor that isn't ready gives the flag its default value, for reason error(vendorNotReady)")
    func vendorNotReady() {
        let flag = FeatureFlag("new-checkout", default: true)
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willThrow(VendorError.notReady)
        let sut = FlagClient(vendor: vendor)
        let expected = FlagEvaluation(value: true, reason: .error(.vendorNotReady))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A vendor that failed gives the flag its default value, for reason error(vendorFailure)")
    func vendorFailure() {
        let flag = FeatureFlag("new-checkout", default: true)
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willThrow(VendorError.failed)
        let sut = FlagClient(vendor: vendor)
        let expected = FlagEvaluation(value: true, reason: .error(.vendorFailure))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A vendor's answer of the wrong type gives the default value, for reason error(typeMismatch)")
    func typeMismatch() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .string("true")]))
        let expected = FlagEvaluation(value: false, reason: .error(.typeMismatch))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("The client asks the vendor for the flag's key in the context it is given, once")
    func passesKeyAndContext() {
        let flag = FeatureFlag("new-checkout", default: false)
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendor: vendor)

        _ = sut.evaluation(of: flag, in: context)

        verify(vendor).resolve(.value("new-checkout"), in: .value(context)).called(.once)
    }

    @Test("Without a context the client asks for an anonymous one with no attributes")
    func defaultContext() {
        let flag = FeatureFlag("new-checkout", default: false)
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(nil)
        let sut = FlagClient(vendor: vendor)
        let expected = EvaluationContext(targetingKey: nil, attributes: [:])

        _ = sut.value(of: flag)

        verify(vendor).resolve(.value("new-checkout"), in: .value(expected)).called(.once)
    }

    @Test("value(of:in:) asks the vendor in the context it is given")
    func valueOfPassesContext() {
        let flag = FeatureFlag("new-checkout", default: false)
        let context = EvaluationContext(targetingKey: "user-3")
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .resolve(.any, in: .any).willReturn(.bool(true))
        let sut = FlagClient(vendor: vendor)

        _ = sut.value(of: flag, in: context)

        verify(vendor).resolve(.value("new-checkout"), in: .value(context)).called(.once)
    }

    @Test("A context holds the targeting key and attributes it is made with")
    func contextHoldsItsValues() {
        let expectedKey: String? = "user-1"
        let expectedAttributes: [String: FlagValue] = ["plan": .string("pro"), "seats": .int(3)]

        let actual = EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro"), "seats": .int(3)])

        #expect(actual.targetingKey == expectedKey)
        #expect(actual.attributes == expectedAttributes)
    }

    @Test("A flag holds the key and default value it is made with")
    func flagHoldsItsValues() {
        let expectedKey = "title"
        let expectedDefault = "Welcome"

        let actual = FeatureFlag("title", default: "Welcome")

        #expect(actual.key == expectedKey)
        #expect(actual.defaultValue == expectedDefault)
    }

    @Test("value(of:) is the evaluation's value, whatever the reason")
    func valueOf() {
        let resolved = FeatureFlag("known", default: 1)
        let missing = FeatureFlag("unknown", default: 2)
        let sut = FlagClient(vendor: StaticVendor(["known": .int(10)]))
        let expected = [10, 2]

        let actual = [sut.value(of: resolved), sut.value(of: missing)]

        #expect(actual == expected)
    }

    @Test("A String, Int and Double flag each take the vendor's value")
    func scalarTypes() {
        let sut = FlagClient(vendor: StaticVendor([
            "title": .string("Hello"),
            "limit": .int(-3),
            "ratio": .double(0.25)
        ]))
        let expectedTitle = "Hello"
        let expectedLimit = -3
        let expectedRatio = 0.25

        let actualTitle = sut.value(of: FeatureFlag("title", default: ""))
        let actualLimit = sut.value(of: FeatureFlag("limit", default: 0))
        let actualRatio = sut.value(of: FeatureFlag("ratio", default: 1.0))

        #expect(actualTitle == expectedTitle)
        #expect(actualLimit == expectedLimit)
        #expect(actualRatio == expectedRatio)
    }

    @Test("The static vendor answers the same whatever the context")
    func staticIgnoresContext() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let context = EvaluationContext(targetingKey: "user-2", attributes: ["country": .string("NZ")])
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        let actual = sut.evaluation(of: flag, in: context)

        #expect(actual == expected)
    }
}
