// Each test is self-contained; see FlagClientTests.swift. No test sleeps: a stream's first element
// is requested before an override changes, which subscribes the stream to the overrides' changes.

import FeatureFlags
import Mockable
import Testing

@Suite("FlagClient: overrides", .timeLimit(.minutes(1)))
struct FlagClientOverrideTests {
    @Test("An override wins over the vendor's value, for reason override")
    func overrideWins() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true)]),
            overrides: InMemoryOverrideStore(["new-checkout": .bool(false)])
        )
        let expected = FlagEvaluation(value: false, reason: .override)

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A flag with an override has it although the vendor has no value for the flag")
    func overrideWithoutVendorValue() {
        let flag = FeatureFlag("limit", default: 0)
        let sut = FlagClient(vendor: StaticVendor([:]), overrides: InMemoryOverrideStore(["limit": .int(5)]))
        let expected = FlagEvaluation(value: 5, reason: .override)

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A flag with an override doesn't ask the vendor")
    func overrideSkipsVendor() {
        let flag = FeatureFlag("new-checkout", default: false)
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willReturn(.bool(false))
        let sut = FlagClient(vendor: vendor, overrides: InMemoryOverrideStore(["new-checkout": .bool(true)]))

        _ = sut.evaluation(of: flag)

        verify(vendor).resolve(.any, in: .any).called(.never)
    }

    @Test("The client asks the overrides for the flag's key, once")
    func asksOverridesForKey() {
        let flag = FeatureFlag("new-checkout", default: false)
        let overrides = MockOverrideStore()
        given(overrides).value(forKey: .any).willReturn(nil)
        let sut = FlagClient(vendor: StaticVendor([:]), overrides: overrides)

        _ = sut.evaluation(of: flag)

        verify(overrides).value(forKey: .value("new-checkout")).called(.once)
    }

    @Test("An override of another flag leaves the vendor's value")
    func otherFlagsOverride() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true)]),
            overrides: InMemoryOverrideStore(["other": .bool(false)])
        )
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A stored override the flag's type can't hold is ignored, and the vendor answers")
    func mismatchedOverrideIgnored() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true)]),
            overrides: InMemoryOverrideStore(["new-checkout": .string("yes")])
        )
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("A client made without overrides has an empty store, so the vendor answers")
    func defaultStoreIsEmpty() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("Setting an override through the client stores it under the flag's key, and the flag has it")
    func setOverride() throws {
        let flag = FeatureFlag("limit", default: 0)
        let overrides = InMemoryOverrideStore()
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]), overrides: overrides)
        let expectedStored: FlagValue? = .int(2)
        let expected = FlagEvaluation(value: 2, reason: .override)

        try sut.setOverride(.int(2), for: flag)
        let actual = sut.evaluation(of: flag)

        #expect(overrides.value(forKey: "limit") == expectedStored)
        #expect(actual == expected)
    }

    @Test("An override the flag's type can't hold throws TypeMismatch and stores nothing")
    func setMismatchedOverride() {
        let flag = FeatureFlag("new-checkout", default: false)
        let overrides = InMemoryOverrideStore()
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]), overrides: overrides)

        #expect(throws: TypeMismatch()) { try sut.setOverride(.string("yes"), for: flag) }

        #expect(overrides.value(forKey: "new-checkout") == nil)
    }

    @Test("Removing the override restores the vendor's value")
    func removeOverride() {
        let flag = FeatureFlag("new-checkout", default: false)
        let sut = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true)]),
            overrides: InMemoryOverrideStore(["new-checkout": .bool(false)])
        )
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))

        sut.removeOverride(for: flag)
        let actual = sut.evaluation(of: flag)

        #expect(actual == expected)
    }

    @Test("Removing one flag's override leaves the others'")
    func removeOneOverride() {
        let checkout = FeatureFlag("new-checkout", default: false)
        let limit = FeatureFlag("limit", default: 0)
        let sut = FlagClient(
            vendor: StaticVendor([:]),
            overrides: InMemoryOverrideStore(["new-checkout": .bool(true), "limit": .int(5)])
        )
        let expected = FlagEvaluation(value: 5, reason: .override)

        sut.removeOverride(for: checkout)
        let actual = sut.evaluation(of: limit)

        #expect(actual == expected)
    }

    @Test("Removing all overrides restores every flag's vendor value or default")
    func removeAllOverrides() {
        let checkout = FeatureFlag("new-checkout", default: false)
        let limit = FeatureFlag("limit", default: 0)
        let sut = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true)]),
            overrides: InMemoryOverrideStore(["new-checkout": .bool(false), "limit": .int(5)])
        )
        let expectedCheckout = FlagEvaluation(value: true, reason: .resolved(by: "StaticVendor"))
        let expectedLimit = FlagEvaluation(value: 0, reason: .default)

        sut.removeAllOverrides()
        let actualCheckout = sut.evaluation(of: checkout)
        let actualLimit = sut.evaluation(of: limit)

        #expect(actualCheckout == expectedCheckout)
        #expect(actualLimit == expectedLimit)
    }

    @Test("Setting an override emits it on the flag's stream")
    func setOverrideEmits() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]))
        let expectedInitial: Int? = 1
        let expectedOverridden: Int? = 2
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        try sut.setOverride(.int(2), for: flag)
        let actualOverridden = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualOverridden == expectedOverridden)
    }

    @Test("Removing the override emits the vendor's value on the flag's stream")
    func removeOverrideEmits() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]), overrides: InMemoryOverrideStore(["limit": .int(2)]))
        let expectedInitial: Int? = 2
        let expectedRestored: Int? = 1
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        sut.removeOverride(for: flag)
        let actualRestored = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualRestored == expectedRestored)
    }

    @Test("Removing all overrides emits each flag's vendor value on its stream")
    func removeAllOverridesEmits() async throws {
        let checkout = FeatureFlag("new-checkout", default: false)
        let limit = FeatureFlag("limit", default: 0)
        let sut = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true), "limit": .int(1)]),
            overrides: InMemoryOverrideStore(["new-checkout": .bool(false), "limit": .int(2)])
        )
        let expectedCheckout: Bool? = true
        let expectedLimit: Int? = 1
        var checkoutIterator = sut.values(of: checkout).makeAsyncIterator()
        var limitIterator = sut.values(of: limit).makeAsyncIterator()
        _ = try await checkoutIterator.next()
        _ = try await limitIterator.next()

        sut.removeAllOverrides()
        let actualCheckout = try await checkoutIterator.next()
        let actualLimit = try await limitIterator.next()

        #expect(actualCheckout == expectedCheckout)
        #expect(actualLimit == expectedLimit)
    }
}
