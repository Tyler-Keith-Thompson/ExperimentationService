// The tests run on the Mac; Linux builds this target empty, without DebugDrawer.
// Each test is self-contained: it builds its own client, vendor and provider.
#if os(macOS)
import DebugDrawerFeatureFlagsPlugin
import FeatureFlags
import FeatureFlagsDebugDrawer
import Mockable
import Testing

@Suite("FlagClientProvider")
struct FlagClientProviderTests {
    private enum CheckoutLayout: String, Codable, CaseIterable, FlagValueConvertible {
        case control, singlePage, stepped
    }

    private enum Theme: String, Codable, FlagValueConvertible {
        case light, dark
    }

    @Test("flags() lists each entry in order, with its title, its detail, its live value and why it has its value")
    func listsEntries() throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let retries = FeatureFlags.FeatureFlag("retries", default: 1)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true), "retries": .int(3)], name: "remote"))
        let sut = try FlagClientProvider(client: client, entries: [
            .flag(newCheckout, title: "New checkout", detail: "The one-page payment sheet"),
            .flag(retries)
        ])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(
                key: "new-checkout",
                liveValue: .bool(true),
                title: "New checkout",
                detail: "The one-page payment sheet\nReason: resolved by remote"
            ),
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "retries", liveValue: .number(3), detail: "Reason: resolved by remote")
        ]

        let actual = sut.flags()

        #expect(actual == expected)
    }

    @Test("No entries list no flags")
    func noEntries() throws {
        let sut = try FlagClientProvider(client: FlagClient(vendors: []), entries: [])

        let actual = sut.flags()

        #expect(actual.isEmpty)
    }

    @Test("An overridden flag's live value is its value without the override, and its reason says it is overridden")
    func overriddenFlag() throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)], name: "remote"))
        try client.setOverride(.bool(false), for: newCheckout)
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout)])
        let expected = [DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "new-checkout", liveValue: .bool(true), detail: "Reason: overridden")]
        let expectedCurrent = FeatureFlagValue.bool(false)

        let actual = sut.flags()

        #expect(actual == expected)
        #expect(sut.currentValue(forKey: "new-checkout") == expectedCurrent)
    }

    @Test("A flag shut off by a tripped breaker says so, its live value the off value")
    func trippedBreaker() throws {
        let payments = CircuitBreaker("payments")
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        client.trip(payments)
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout)])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "new-checkout", liveValue: .bool(false), detail: "Reason: a circuit breaker is tripped")
        ]

        let actual = sut.flags()

        #expect(actual == expected)
    }

    @Test("A locked flag says it is locked, its live value the one it was locked at")
    func lockedFlag() throws {
        let retries = FeatureFlags.FeatureFlag("retries", default: 1)
        let vendor = StaticVendor(["retries": .int(3)])
        let client = FlagClient(vendor: vendor)
        client.lock(retries)
        _ = vendor.updateValue(.int(7), forKey: "retries")
        let sut = try FlagClientProvider(client: client, entries: [.flag(retries)])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "retries", liveValue: .number(3), detail: "Reason: locked while its feature runs")
        ]

        let actual = sut.flags()

        #expect(actual == expected)
    }

    @Test("A flag no vendor answers for says it has its default value")
    func defaultValue() throws {
        let discount = FeatureFlags.FeatureFlag("discount", default: 0.25)
        let sut = try FlagClientProvider(client: FlagClient(vendors: []), entries: [.flag(discount)])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "discount", liveValue: .number(0.25), detail: "Reason: no vendor answered, so the default")
        ]

        let actual = sut.flags()

        #expect(actual == expected)
    }

    @Test("A flag whose vendor hadn't loaded yet says so")
    func vendorNotReady() throws {
        let greeting = FeatureFlags.FeatureFlag("greeting", default: "Hi")
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willThrow(VendorError.notReady)
        let sut = try FlagClientProvider(client: FlagClient(vendor: vendor), entries: [.flag(greeting)])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(
                key: "greeting",
                liveValue: .string("Hi"),
                detail: "Reason: a vendor hadn't loaded yet, so the default"
            )
        ]

        let actual = sut.flags()

        #expect(actual == expected)
    }

    @Test("A flag whose vendor failed says so")
    func vendorFailure() throws {
        let greeting = FeatureFlags.FeatureFlag("greeting", default: "Hi")
        let vendor = MockVendor()
        given(vendor).resolve(.any, in: .any).willThrow(VendorError.failed)
        let sut = try FlagClientProvider(client: FlagClient(vendor: vendor), entries: [.flag(greeting)])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "greeting", liveValue: .string("Hi"), detail: "Reason: a vendor failed, so the default")
        ]

        let actual = sut.flags()

        #expect(actual == expected)
    }

    @Test("A flag whose vendor answered with another type says so")
    func typeMismatch() throws {
        let greeting = FeatureFlags.FeatureFlag("greeting", default: "Hi")
        let client = FlagClient(vendor: StaticVendor(["greeting": .bool(true)]))
        let sut = try FlagClientProvider(client: client, entries: [.flag(greeting)])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(
                key: "greeting",
                liveValue: .string("Hi"),
                detail: "Reason: a vendor answered with another type, so the default"
            )
        ]

        let actual = sut.flags()

        #expect(actual == expected)
    }

    @Test("Flags are evaluated in the provider's context")
    func evaluatesInContext() throws {
        let greeting = FeatureFlags.FeatureFlag("greeting", default: "Hi")
        let context = EvaluationContext(targetingKey: "user-1")
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .resolve(.any, in: .any).willReturn(.string("Hello"))
        let sut = try FlagClientProvider(client: FlagClient(vendor: vendor), entries: [.flag(greeting)], context: context)

        _ = sut.currentValue(forKey: "greeting")
        _ = sut.flags()

        verify(vendor).resolve(.value("greeting"), in: .value(context)).called(.exactly(3))
        verify(vendor).resolve(.any, in: .value(EvaluationContext())).called(.never)
    }

    @Test("A string-backed experiment shows its variant's raw value and names every variant of a CaseIterable type")
    func experimentVariants() throws {
        let checkoutLayout = Experiment("checkout-layout", control: CheckoutLayout.control)
        let client = FlagClient(vendor: StaticVendor(["checkout-layout": .string("stepped")], name: "remote"))
        let sut = try FlagClientProvider(client: client, entries: [.experiment(checkoutLayout, title: "Checkout layout")])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(
                key: "checkout-layout",
                liveValue: .string("stepped"),
                title: "Checkout layout",
                detail: "Reason: resolved by remote\nVariants: control, singlePage, stepped"
            )
        ]

        let actual = sut.flags()

        #expect(actual == expected)
    }

    @Test("An experiment whose variants aren't CaseIterable names none")
    func experimentWithoutCases() throws {
        let theme = Experiment("theme", control: Theme.light)
        let sut = try FlagClientProvider(client: FlagClient(vendors: []), entries: [.experiment(theme, detail: "The app's colors")])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(
                key: "theme",
                liveValue: .string("light"),
                detail: "The app's colors\nReason: no vendor answered, so the default"
            )
        ]

        let actual = sut.flags()

        #expect(actual == expected)
    }

    @Test("currentValue(forKey:) is the value the app reads, and nil for a key no entry has")
    func currentValue() throws {
        let theme = FeatureFlags.FeatureFlag("theme", default: Theme.light)
        let client = FlagClient(vendor: StaticVendor(["theme": .string("dark")]))
        let sut = try FlagClientProvider(client: client, entries: [.flag(theme)])
        let expected = FeatureFlagValue.string("dark")

        let actual = sut.currentValue(forKey: "theme")

        #expect(actual == expected)
        #expect(sut.currentValue(forKey: "unknown") == nil)
    }

    @Test("Setting a Bool override changes the client's value")
    func overrideBool() throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout)])
        let expected = FlagEvaluation(value: true, reason: .override)

        sut.setOverride(.bool(true), forKey: "new-checkout")

        let actual = client.evaluation(of: newCheckout)
        #expect(actual == expected)
    }

    @Test("A whole number overrides an Int flag")
    func overrideInt() throws {
        let retries = FeatureFlags.FeatureFlag("retries", default: 1)
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [.flag(retries)])
        let expected = 5

        sut.setOverride(.number(5), forKey: "retries")

        let actual = client.value(of: retries)
        #expect(actual == expected)
    }

    @Test("A fraction doesn't override an Int flag")
    func fractionForInt() throws {
        let retries = FeatureFlags.FeatureFlag("retries", default: 1)
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [.flag(retries)])

        sut.setOverride(.number(2.5), forKey: "retries")

        #expect(client.overrides.value(forKey: "retries") == nil)
    }

    @Test("A number overrides a Double flag")
    func overrideDouble() throws {
        let discount = FeatureFlags.FeatureFlag("discount", default: 0.1)
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [.flag(discount)])
        let expected = 0.5

        sut.setOverride(.number(0.5), forKey: "discount")

        let actual = client.value(of: discount)
        #expect(actual == expected)
    }

    @Test("Text overrides a String flag")
    func overrideString() throws {
        let greeting = FeatureFlags.FeatureFlag("greeting", default: "Hi")
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [.flag(greeting)])
        let expected = "Hello"

        sut.setOverride(.string("Hello"), forKey: "greeting")

        let actual = client.value(of: greeting)
        #expect(actual == expected)
    }

    @Test("A raw value overrides a flag of a string-backed type")
    func overrideRawValue() throws {
        let theme = FeatureFlags.FeatureFlag("theme", default: Theme.light)
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [.flag(theme)])
        let expected = Theme.dark

        sut.setOverride(.string("dark"), forKey: "theme")

        let actual = client.value(of: theme)
        #expect(actual == expected)
    }

    @Test("A variant's name overrides an experiment, for both kinds of variant type")
    func overrideVariant() throws {
        let checkoutLayout = Experiment("checkout-layout", control: CheckoutLayout.control)
        let theme = Experiment("theme", control: Theme.light)
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [.experiment(checkoutLayout), .experiment(theme)])
        let expectedLayout = CheckoutLayout.singlePage
        let expectedTheme = Theme.dark

        sut.setOverride(.string("singlePage"), forKey: "checkout-layout")
        sut.setOverride(.string("dark"), forKey: "theme")

        #expect(client.variant(of: checkoutLayout) == expectedLayout)
        #expect(client.variant(of: theme) == expectedTheme)
    }

    @Test("A name no variant has doesn't override an experiment")
    func unknownVariant() throws {
        let checkoutLayout = Experiment("checkout-layout", control: CheckoutLayout.control)
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [.experiment(checkoutLayout)])

        sut.setOverride(.string("sideways"), forKey: "checkout-layout")

        #expect(client.overrides.value(forKey: "checkout-layout") == nil)
    }

    @Test("A value of another kind overrides no flag", arguments: [FeatureFlagValue.string("on"), .number(1)])
    func otherKind(value: FeatureFlagValue) throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let greeting = FeatureFlags.FeatureFlag("greeting", default: "Hi")
        let retries = FeatureFlags.FeatureFlag("retries", default: 1)
        let discount = FeatureFlags.FeatureFlag("discount", default: 0.1)
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout), .flag(greeting), .flag(retries), .flag(discount)])
        let mismatched: [FeatureFlagValue: [String]] = [
            .string("on"): ["new-checkout", "retries", "discount"],
            .number(1): ["new-checkout", "greeting"]
        ]
        let keys = try #require(mismatched[value])

        for key in keys {
            sut.setOverride(value, forKey: key)
        }

        let actual = keys.compactMap { client.overrides.value(forKey: $0) }
        #expect(actual.isEmpty)
    }

    @Test("A Bool flag takes no number, and a text flag no Bool")
    func boolMismatch() throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let greeting = FeatureFlags.FeatureFlag("greeting", default: "Hi")
        let theme = FeatureFlags.FeatureFlag("theme", default: Theme.light)
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout), .flag(greeting), .flag(theme)])

        sut.setOverride(.number(0), forKey: "new-checkout")
        sut.setOverride(.bool(true), forKey: "greeting")
        sut.setOverride(.bool(true), forKey: "theme")

        #expect(client.overrides.value(forKey: "new-checkout") == nil)
        #expect(client.overrides.value(forKey: "greeting") == nil)
        #expect(client.overrides.value(forKey: "theme") == nil)
    }

    @Test("Overriding a key no entry has changes nothing")
    func overrideUnknownKey() throws {
        let client = FlagClient(vendors: [])
        let sut = try FlagClientProvider(client: client, entries: [])

        sut.setOverride(.bool(true), forKey: "unknown")

        #expect(client.overrides.value(forKey: "unknown") == nil)
    }

    @Test("Clearing an override lets the vendor answer again, and clearing a key no entry has changes nothing")
    func clearOverride() throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let other = FeatureFlags.FeatureFlag("other", default: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)], name: "remote"))
        try client.setOverride(.bool(false), for: newCheckout)
        try client.setOverride(.bool(true), for: other)
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout)])
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "remote"))
        let expectedOther = FlagValue.bool(true)

        sut.clearOverride(forKey: "new-checkout")
        sut.clearOverride(forKey: "other")

        let actual = client.evaluation(of: newCheckout)
        #expect(actual == expected)
        #expect(client.overrides.value(forKey: "other") == expectedOther)
    }

    @Test("Two entries with one key throw DuplicateKey")
    func duplicateKey() {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let alsoNewCheckout = FeatureFlags.FeatureFlag("new-checkout", default: "on")
        func makeProvider() throws(FlagClientProvider.DuplicateKey) -> FlagClientProvider {
            try FlagClientProvider(client: FlagClient(vendors: []), entries: [.flag(newCheckout), .flag(alsoNewCheckout)])
        }

        #expect(throws: FlagClientProvider.DuplicateKey()) { try makeProvider() }
    }

    @Test("The provider keeps the client, entries and context it was given")
    func properties() throws {
        let entries: [FlagClientProvider.Entry] = [
            .flag(FeatureFlags.FeatureFlag("new-checkout", default: false), title: "New checkout", detail: "The payment sheet")
        ]
        let context = EvaluationContext(targetingKey: "user-1")
        let expectedKeys = ["new-checkout"]
        let expectedTitles = ["New checkout"]
        let expectedDetails = ["The payment sheet"]

        let sut = try FlagClientProvider(client: FlagClient(vendors: []), entries: entries, context: context)

        #expect(sut.entries.map(\.key) == expectedKeys)
        #expect(sut.entries.map(\.title) == expectedTitles)
        #expect(sut.entries.map(\.detail) == expectedDetails)
        #expect(sut.context == context)
        #expect(sut.client.vendors.isEmpty)
    }
}
#endif
