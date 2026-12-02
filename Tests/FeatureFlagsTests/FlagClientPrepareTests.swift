// Each test is self-contained; see FlagClientTests.swift.

import FeatureFlags
import Mockable
import Testing

@Suite("FlagClient: preparing for a context", .timeLimit(.minutes(1)))
struct FlagClientPrepareTests {
    @Test("Preparing a client prepares each of its vendors for the context, once")
    func preparesEveryVendor() async {
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])
        let first = MockVendor()
        given(first).prepare(for: .any).willReturn()
        let second = MockVendor()
        given(second).prepare(for: .any).willReturn()
        let sut = FlagClient(vendors: [first, second])

        await sut.prepare(for: context)

        verify(first).prepare(for: .value(context)).called(.once)
        verify(second).prepare(for: .value(context)).called(.once)
    }

    @Test("A vendor that doesn't implement prepare returns at once, and its answers stand")
    func defaultPrepareReturns() async {
        let flag = FeatureFlag("new-checkout", default: false)
        let context = EvaluationContext(targetingKey: "user-1")
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        await sut.prepare(for: context)
        let actual = sut.evaluation(of: flag, in: context)

        #expect(actual == expected)
    }

    @Test("Preparing a client with no vendors returns")
    func noVendors() async {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(vendors: [])
        let expected = FlagEvaluation(value: false, reason: .default)

        await sut.prepare(for: EvaluationContext())
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }
}
