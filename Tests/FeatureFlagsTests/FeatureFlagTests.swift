// Each test is self-contained; see FlagClientTests.swift.

import FeatureFlags
import Testing

@Suite("FeatureFlag")
struct FeatureFlagTests {
    @Test("Guarding a flag leaves the original unguarded")
    func guardedLeavesOriginal() {
        let payments = CircuitBreaker("payments")
        let original = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        sut.trip(payments)
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        _ = original.guarded(by: payments, whenTripped: false)
        let actual = sut.evaluation(of: original)

        #expect(actual == expected)
    }

    @Test("A guarded flag keeps its key and default value")
    func guardedKeepsKeyAndDefault() {
        let flag = FeatureFlag("limit", default: 7)
        let expectedKey = "limit"
        let expectedDefault = 7

        let actual = flag.guarded(by: CircuitBreaker("payments"), whenTripped: 0)

        #expect(actual.key == expectedKey)
        #expect(actual.defaultValue == expectedDefault)
    }

    @Test("Flags are equal when their keys, defaults and guards are")
    func equalityIncludesGuards() {
        let payments = CircuitBreaker("payments")
        let flag = FeatureFlag("limit", default: 0)
        let same = FeatureFlag("limit", default: 0).guarded(by: payments, whenTripped: 1)
        let otherOffValue = flag.guarded(by: payments, whenTripped: 2)
        let otherBreaker = flag.guarded(by: CircuitBreaker("search"), whenTripped: 1)

        let actual = flag.guarded(by: payments, whenTripped: 1)

        #expect(actual == same)
        #expect(actual.hashValue == same.hashValue)
        #expect(actual != flag)
        #expect(actual != otherOffValue)
        #expect(actual != otherBreaker)
    }

    @Test("Breakers are equal when their names are")
    func breakerEquality() {
        let same = CircuitBreaker("payments")
        let other = CircuitBreaker("search")
        let expectedName = "payments"

        let actual = CircuitBreaker("payments")

        #expect(actual == same)
        #expect(actual != other)
        #expect(actual.name == expectedName)
    }
}
