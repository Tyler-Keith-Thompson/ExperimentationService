// The Swift samples of the Getting started article (ExperimentationService.docc/GettingStarted.md),
// copied verbatim, so the article cannot drift from the code. A line the article follows with a
// `// value` comment is wrapped in an assertion of that value. The article's Package.swift
// snippets are manifest code, which no test target can compile.

import ExperimentationService
import Testing

@Suite("Getting started article", .timeLimit(.minutes(1)))
struct GettingStartedArticleTests {
    @Test("A client reads a vendor's answer, a flag's default for a key no vendor knows, and the vendor that answered")
    func readAValue() {
        let newCheckout = FeatureFlag("new-checkout", default: false)
        let checkoutLimit = FeatureFlag("checkout-limit", default: 3)
        let vendor = StaticVendor(["new-checkout": .bool(true)])
        let client = FlagClient(vendor: vendor)
        let expectedNewCheckout = true
        let expectedLimit = 3
        let expectedReason = FlagEvaluation<Bool>.Reason.resolved(by: "StaticVendor")

        let actualNewCheckout = client.value(of: newCheckout)
        let actualLimit = client.value(of: checkoutLimit)
        let actualReason = client.evaluation(of: newCheckout).reason

        #expect(actualNewCheckout == expectedNewCheckout)
        #expect(actualLimit == expectedLimit)
        #expect(actualReason == expectedReason)
    }

    @Test("A static vendor gives the same answer in any evaluation context")
    func readInAContext() {
        let newCheckout = FeatureFlag("new-checkout", default: false)
        let vendor = StaticVendor(["new-checkout": .bool(true)])
        let client = FlagClient(vendor: vendor)
        let expected = true

        let context = EvaluationContext(targetingKey: "user-42", attributes: ["plan": .string("pro")])
        let actual = client.value(of: newCheckout, in: context)

        #expect(actual == expected)
    }

    @Test("A flag's stream gives its current value, then its value after the vendor changes it")
    func followChanges() async throws {
        let newCheckout = FeatureFlag("new-checkout", default: false)
        let vendor = StaticVendor(["new-checkout": .bool(true)])
        let client = FlagClient(vendor: vendor)
        let expectedInitial: Bool? = true
        let expectedChanged: Bool? = false

        var values = client.values(of: newCheckout).makeAsyncIterator()
        let actualInitial = try await values.next()
        vendor.updateValue(.bool(false), forKey: "new-checkout")
        let actualChanged = try await values.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualChanged == expectedChanged)
    }
}
