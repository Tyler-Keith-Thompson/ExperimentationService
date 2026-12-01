// The samples of the Precedence article (ExperimentationService.docc/Precedence.md), copied
// verbatim, so the article cannot drift from the code. A line the article follows with a
// `// value, reason` comment is wrapped in an assertion of that evaluation.

import ExperimentationService
import Testing

@Suite("Precedence article")
struct PrecedenceArticleTests {
    @Test("A vendor's answer gives way to a lock, the lock to an override, and the override to a tripped breaker")
    func eachSourceInTurn() throws {
        let payments = CircuitBreaker("payments")
        let limit = FeatureFlag("checkout-limit", default: 1)
            .guarded(by: payments, whenTripped: 0)
        let vendor = StaticVendor(["checkout-limit": .int(5)])
        let client = FlagClient(vendor: vendor)
        let expectedResolved = FlagEvaluation(value: 5, reason: .resolved(by: "StaticVendor"))
        let expectedLocked = FlagEvaluation(value: 5, reason: .locked)
        let expectedOverride = FlagEvaluation(value: 10, reason: .override)
        let expectedTripped = FlagEvaluation(value: 0, reason: .circuitBreaker)

        let actualResolved = client.evaluation(of: limit)

        client.lock(limit)
        vendor.updateValue(.int(8), forKey: "checkout-limit")
        let actualLocked = client.evaluation(of: limit)

        try client.setOverride(.int(10), for: limit)
        let actualOverride = client.evaluation(of: limit)

        client.trip(payments)
        let actualTripped = client.evaluation(of: limit)

        #expect(actualResolved == expectedResolved)
        #expect(actualLocked == expectedLocked)
        #expect(actualOverride == expectedOverride)
        #expect(actualTripped == expectedTripped)
    }

    @Test("Resetting, removing the override and unlocking give back each source below in turn")
    func unwindingTheSources() throws {
        let payments = CircuitBreaker("payments")
        let limit = FeatureFlag("checkout-limit", default: 1)
            .guarded(by: payments, whenTripped: 0)
        let vendor = StaticVendor(["checkout-limit": .int(5)])
        let client = FlagClient(vendor: vendor)
        client.lock(limit)
        vendor.updateValue(.int(8), forKey: "checkout-limit")
        try client.setOverride(.int(10), for: limit)
        client.trip(payments)
        let expectedReset = FlagEvaluation(value: 10, reason: .override)
        let expectedOverrideRemoved = FlagEvaluation(value: 5, reason: .locked)
        let expectedUnlocked = FlagEvaluation(value: 8, reason: .resolved(by: "StaticVendor"))

        client.reset(payments)
        let actualReset = client.evaluation(of: limit)
        client.removeOverride(for: limit)
        let actualOverrideRemoved = client.evaluation(of: limit)
        client.unlock(limit)
        let actualUnlocked = client.evaluation(of: limit)

        #expect(actualReset == expectedReset)
        #expect(actualOverrideRemoved == expectedOverrideRemoved)
        #expect(actualUnlocked == expectedUnlocked)
    }

    @Test("A flag no vendor answers has its default for reason default, and one a vendor mistypes for reason error")
    func defaultAndErrors() {
        let checkoutLimit = FeatureFlag("checkout-limit", default: 1)
        let expectedDefault = FlagEvaluation(value: 1, reason: .default)
        let expectedMismatch = FlagEvaluation(value: 1, reason: .error(.typeMismatch))

        let actualDefault = FlagClient(vendors: []).evaluation(of: checkoutLimit)

        let mismatched = FlagClient(vendor: StaticVendor(["checkout-limit": .string("five")]))
        let actualMismatch = mismatched.evaluation(of: checkoutLimit)

        #expect(actualDefault == expectedDefault)
        #expect(actualMismatch == expectedMismatch)
    }

    @Test("An override the flag's type can't hold throws TypeMismatch and stores nothing")
    func overrideOfTheWrongType() {
        let checkoutLimit = FeatureFlag("checkout-limit", default: 1)
        let sut = FlagClient(vendors: [])
        let expected = FlagEvaluation(value: 1, reason: .default)

        #expect(throws: TypeMismatch.self) {
            try sut.setOverride(.string("five"), for: checkoutLimit)
        }
        let actual = sut.evaluation(of: checkoutLimit)

        #expect(actual == expected)
    }
}
