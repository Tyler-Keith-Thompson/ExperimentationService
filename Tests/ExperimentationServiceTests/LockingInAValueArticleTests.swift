// The samples of the Locking in a value article (ExperimentationService.docc/LockingInAValue.md),
// copied verbatim, so the article cannot drift from the code. A line the article follows with a
// `// value` comment is wrapped in an assertion of that value.

import ExperimentationService
import Testing

@Suite("Locking in a value article")
struct LockingInAValueArticleTests {
    @Test("A locked flag keeps the value it was locked at until it is unlocked, and locking again keeps it")
    func lockWhenTheFeatureStarts() {
        let checkoutLayout = FeatureFlag("checkout-layout", default: "classic")
        let vendor = StaticVendor(["checkout-layout": .string("single-page")])
        let client = FlagClient(vendor: vendor)
        let expectedLocked = "single-page"
        let expectedUnlocked = "stepped"

        let actualLock = client.lock(checkoutLayout)
        vendor.updateValue(.string("stepped"), forKey: "checkout-layout")
        let actualAfterChange = client.value(of: checkoutLayout)
        let actualRelock = client.lock(checkoutLayout)

        client.unlock(checkoutLayout)
        let actualUnlocked = client.value(of: checkoutLayout)

        #expect(actualLock == expectedLocked)
        #expect(actualAfterChange == expectedLocked)
        #expect(actualRelock == expectedLocked)
        #expect(actualUnlocked == expectedUnlocked)
    }

    @Test("A flag locked while no vendor answers is locked at its default and keeps it")
    func lockedAtTheDefault() {
        let banner = FeatureFlag("holiday-banner", default: false)
        let vendor = StaticVendor([:])
        let client = FlagClient(vendor: vendor)
        let expectedValue = false
        let expectedLock: LockedValue? = .default

        let actualLock = client.lock(banner)
        let actualStored = client.locks.value(for: LockKey(flagKey: "holiday-banner"))
        vendor.updateValue(.bool(true), forKey: "holiday-banner")
        let actualAfterChange = client.value(of: banner)

        #expect(actualLock == expectedValue)
        #expect(actualStored == expectedLock)
        #expect(actualAfterChange == expectedValue)
    }

    @Test("A client given saved locks answers with them over its vendor")
    func savedLocks() {
        let vendor = StaticVendor(["checkout-layout": .string("stepped")])
        let saved = InMemoryLockStore([LockKey(flagKey: "checkout-layout"): .value(.string("single-page"))])
        let client = FlagClient(vendor: vendor, locks: saved)
        let expected = "single-page"

        let actual = client.value(of: FeatureFlag("checkout-layout", default: "classic"))

        #expect(actual == expected)
    }
}
