// Each test is self-contained; see FlagClientTests.swift. No test sleeps: a stream's first element
// is requested before an override changes, which subscribes the stream to the overrides' changes.

import Afluent
import FeatureFlags
import Mockable
import Testing

@Suite("Experiment", .timeLimit(.minutes(1)))
struct ExperimentTests {
    private enum CheckoutLayout: String, Codable, FlagValueConvertible {
        case control, singlePage, stepped
    }

    @Test("The static vendor assigns a String-backed enum variant")
    func assignsVariant() {
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.control)
        let sut = FlagClient(vendor: StaticVendor(["checkout-layout": .string("stepped")]))
        let expected = FlagEvaluation(value: CheckoutLayout.stepped, reason: .resolved(by: "StaticVendor"))

        let actual = sut.assignment(of: experiment)

        #expect(actual == expected)
    }

    @Test("A variant the type doesn't have gives the control variant, for reason error(typeMismatch)")
    func unknownVariant() {
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.control)
        let sut = FlagClient(vendor: StaticVendor(["checkout-layout": .string("carousel")]))
        let expected = FlagEvaluation(value: CheckoutLayout.control, reason: .error(.typeMismatch))

        let actual = sut.assignment(of: experiment)

        #expect(actual == expected)
    }

    @Test("A vendor with no answer gives the control variant, for reason default")
    func missingAssignment() {
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.singlePage)
        let sut = FlagClient(vendor: StaticVendor([:]))
        let expected = FlagEvaluation(value: CheckoutLayout.singlePage, reason: .default)

        let actual = sut.assignment(of: experiment)

        #expect(actual == expected)
    }

    @Test("Overriding the experiment's flag changes its variant, and the stream emits it")
    func overrideEmits() async throws {
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.control)
        let sut = FlagClient(vendor: StaticVendor(["checkout-layout": .string("singlePage")]))
        let expectedInitial: CheckoutLayout? = .singlePage
        let expectedOverridden: CheckoutLayout? = .stepped
        var iterator = sut.variants(of: experiment).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        try sut.setOverride(.string("stepped"), for: experiment.flag)
        let actualOverridden = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualOverridden == expectedOverridden)
        #expect(sut.assignment(of: experiment).reason == .override)
    }

    @Test("Overriding with a variant the type doesn't have throws TypeMismatch")
    func overrideUnknownVariant() {
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.control)
        let sut = FlagClient(vendor: StaticVendor([:]))

        #expect(throws: TypeMismatch()) {
            try sut.setOverride(.string("carousel"), for: experiment.flag)
        }
    }

    @Test("A tripped breaker guarding the experiment forces the control variant")
    func trippedForcesControl() throws {
        let checkout = CircuitBreaker("checkout")
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.control).guarded(by: checkout)
        let sut = FlagClient(vendor: StaticVendor(["checkout-layout": .string("stepped")]))
        try sut.setOverride(.string("singlePage"), for: experiment.flag)
        let expected = FlagEvaluation(value: CheckoutLayout.control, reason: .circuitBreaker)

        sut.trip(checkout)
        let actual = sut.assignment(of: experiment)

        #expect(actual == expected)
    }

    @Test("A locked experiment keeps its variant when the vendor changes")
    func lockKeepsVariant() {
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.control)
        let vendor = StaticVendor(["checkout-layout": .string("stepped")])
        let sut = FlagClient(vendor: vendor)
        let expected = FlagEvaluation(value: CheckoutLayout.stepped, reason: .locked)

        sut.lock(experiment.flag)
        vendor.updateValue(.string("singlePage"), forKey: "checkout-layout")
        let actual = sut.assignment(of: experiment)

        #expect(actual == expected)
    }

    @Test("variant(of:in:) is the assignment's variant, asked in the context it is given")
    func variantPassesContext() {
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.control)
        let context = EvaluationContext(targetingKey: "user-1")
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .resolve(.any, in: .any).willReturn(.string("singlePage"))
        let sut = FlagClient(vendor: vendor)
        let expected = CheckoutLayout.singlePage

        let actual = sut.variant(of: experiment, in: context)

        #expect(actual == expected)
        verify(vendor).resolve(.value("checkout-layout"), in: .value(context)).called(.once)
    }

    @Test("assignment(of:in:) asks in the context it is given")
    func assignmentPassesContext() {
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.control)
        let context = EvaluationContext(targetingKey: "user-2")
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(nil)
        let sut = FlagClient(vendor: vendor)

        _ = sut.assignment(of: experiment, in: context)

        verify(vendor).resolve(.value("checkout-layout"), in: .value(context)).called(.once)
    }

    @Test("variants(of:in:) asks in the context it is given")
    func variantsPassContext() async throws {
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.control)
        let context = EvaluationContext(targetingKey: "user-3")
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn([String]().async.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.string("stepped"))
        let sut = FlagClient(vendor: vendor)
        let expected: CheckoutLayout? = .stepped
        var iterator = sut.variants(of: experiment, in: context).makeAsyncIterator()

        let actual = try await iterator.next()

        #expect(actual == expected)
        verify(vendor).resolve(.value("checkout-layout"), in: .value(context)).called(.once)
    }

    @Test("An experiment holds its key and control, and guarding it leaves it unguarded")
    func valueSemantics() {
        let original = Experiment("checkout-layout", control: CheckoutLayout.stepped)
        let expectedKey = "checkout-layout"
        let expectedControl = CheckoutLayout.stepped

        let guarded = original.guarded(by: CircuitBreaker("checkout"))

        #expect(original.key == expectedKey)
        #expect(original.control == expectedControl)
        #expect(guarded.key == expectedKey)
        #expect(guarded.control == expectedControl)
        #expect(original != guarded)
        #expect(original.flag == FeatureFlag("checkout-layout", default: CheckoutLayout.stepped))
    }
}
