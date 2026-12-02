// The tests run on the Mac; Linux builds this target empty, without DebugDrawer.
// Discovery through LinkerSets: the plugins' initializers without a list read every registration
// the test binary links, these and ShowingFlagsArticleDeclarations' among them, so each test looks
// for its own and never pins the whole set.
#if os(macOS)
import DebugDrawer
import DebugDrawerFeatureFlagsPlugin
import FeatureFlags
import Foundation
import LinkerSets
import Testing
import ViewInspector
@testable import FeatureFlagsDebugDrawer

private enum Onboarding: String, Codable, CaseIterable, FlagValueConvertible {
    case classic, guided
}

// Each set's three are declared second, first, third in the order the plugins list them. The linker
// currently keeps declaration order within a file, but neither that order nor its reverse is the
// listed one, so a list left in link order fails the order tests whichever way the linker goes.
private enum Registered {
    @LinkerSetEntry(kind: 0x6573_666C)  // "esfl"
    static let limits = FlagClientProvider.Entry.flag(FeatureFlags.FeatureFlag("limits", default: 3))

    @LinkerSetEntry(kind: 0x6573_666C)  // "esfl"
    static let darkMode = FlagClientProvider.Entry.flag(FeatureFlags.FeatureFlag("dark-mode", default: false), title: "Dark mode")

    @LinkerSetEntry(kind: 0x6573_666C)  // "esfl"
    static let onboarding = FlagClientProvider.Entry.experiment(
        Experiment("onboarding-flow", control: Onboarding.classic),
        title: "Onboarding flow"
    )

    @LinkerSetEntry(kind: 0x6573_6362)  // "escb"
    static let ledger = CircuitBreaker("ledger")

    @LinkerSetEntry(kind: 0x6573_6362)  // "escb"
    static let api = CircuitBreaker("api")

    @LinkerSetEntry(kind: 0x6573_6362)  // "escb"
    static let search = CircuitBreaker("search")

    // Records of the plugins' kinds that hold another type, as another library reusing the numbers
    // would write: the plugins leave them out rather than throw.
    @LinkerSetEntry(kind: 0x6573_666C)  // "esfl"
    static let notAnEntry = "not-an-entry"

    @LinkerSetEntry(kind: 0x6573_6362)  // "escb"
    static let notABreaker = "not-a-breaker"
}

@MainActor
@Suite("Plugins over registered flags and breakers", .serialized, .timeLimit(.minutes(1)))
struct RegisteredFlagsTests {
    @Test("A flag and an experiment registered through LinkerSets are in the Feature Flags plugin, with no entries list")
    func registeredFlagsAppear() throws {
        let suite = "RegisteredFlagsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = FlagClient(vendors: [])
        let provider = try FlagClientProvider(client: client)
        let drawer = DebugDrawer(defaults: defaults)
        drawer.installFeatureFlags(provider: provider, storage: UserDefaultsFeatureFlagOverrideStorage(defaults: defaults))
        defer { drawer.unregisterGlobal(id: "FeatureFlagsPlugin") }
        let plugin = try #require(drawer.globalPlugins.first { $0.id == "FeatureFlagsPlugin" })
        let expectedExperiment = "Onboarding flow"
        let expectedVariants = "Reason: no vendor answered, so the default\nVariants: classic, guided"
        let expected = FlagEvaluation(value: true, reason: .override)

        let view = try plugin.body.inspect()
        let actualExperiment = try view.find(text: expectedExperiment).string()
        let actualVariants = try view.find(text: expectedVariants).string()
        try view.find(ViewType.Toggle.self) { try $0.labelView().text().string() == "Dark mode" }.tap()

        let actual = client.evaluation(of: FeatureFlags.FeatureFlag("dark-mode", default: false))
        #expect(actualExperiment == expectedExperiment)
        #expect(actualVariants == expectedVariants)
        #expect(actual == expected)
    }

    @Test("A breaker registered through LinkerSets is in the Circuit Breakers plugin, with no list, and its Trip button trips it")
    func registeredBreakersAppear() throws {
        let search = CircuitBreaker("search")
        let client = FlagClient(vendors: [])
        let sut = try CircuitBreakersPlugin(client: client)
        let expected = CircuitBreaker.State.tripped([.override])

        try sut.body.inspect().find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Trip search by override" }.tap()

        #expect(client.state(of: search) == expected)
    }

    @Test("Registered entries are listed by title, or key without one, ignoring case, then by key")
    func entriesInDisplayOrder() throws {
        let fixtures: Set = ["dark-mode", "limits", "onboarding-flow"]
        let expected = ["dark-mode", "limits", "onboarding-flow"]

        let sut = try FlagClientProvider(client: FlagClient(vendors: []))

        let actual = sut.entries.map(\.key).filter(fixtures.contains)
        #expect(actual == expected)
    }

    @Test("Registered breakers are listed by name")
    func breakersByName() throws {
        let fixtures: Set = ["api", "ledger", "search"]
        let expected = ["api", "ledger", "search"]

        let sut = try CircuitBreakersPlugin(client: FlagClient(vendors: []))

        let actual = sut.breakers.map(\.name).filter(fixtures.contains)
        #expect(actual == expected)
    }

    @Test("A record of kind esfl holding another type is left out, and the provider lists the registered entries")
    func mismatchedEntryLeftOut() throws {
        let mismatched = "not-an-entry"
        let fixtures: Set = ["dark-mode", "limits", "onboarding-flow"]
        let expected = ["dark-mode", "limits", "onboarding-flow"]
        let strangers = LinkerSet<String>(kind: LinkerSetKind(rawValue: 0x6573_666C)).values

        let sut = try FlagClientProvider(client: FlagClient(vendors: []))

        let actual = sut.entries.map(\.key).filter(fixtures.contains)
        #expect(strangers.contains(mismatched))
        #expect(actual == expected)
    }

    @Test("A record of kind escb holding another type is left out, and the plugin lists the registered breakers")
    func mismatchedBreakerLeftOut() throws {
        let mismatched = "not-a-breaker"
        let fixtures: Set = ["api", "ledger", "search"]
        let expected = ["api", "ledger", "search"]
        let strangers = LinkerSet<String>(kind: LinkerSetKind(rawValue: 0x6573_6362)).values

        let sut = try CircuitBreakersPlugin(client: FlagClient(vendors: []))

        let actual = sut.breakers.map(\.name).filter(fixtures.contains)
        #expect(strangers.contains(mismatched))
        #expect(actual == expected)
    }

    @Test("The provider without a list evaluates for the context it is given")
    func registeredContext() throws {
        let vendor = StaticVendor(["dark-mode": .bool(true)], name: "remote")
        let context = EvaluationContext(targetingKey: "user-1")
        let expected = FeatureFlagValue.bool(true)

        let sut = try FlagClientProvider(client: FlagClient(vendor: vendor), context: context)

        #expect(sut.context == context)
        #expect(sut.currentValue(forKey: "dark-mode") == expected)
    }

    @Test("A list given to the provider is all it lists, whatever is registered")
    func listedEntriesOnly() throws {
        let retries = FeatureFlags.FeatureFlag("retries", default: 1)
        let expected = ["retries"]

        let sut = try FlagClientProvider(client: FlagClient(vendors: []), entries: [.flag(retries)])

        #expect(sut.entries.map(\.key) == expected)
    }

    @Test("A list given to the Circuit Breakers plugin is all it lists, whatever is registered")
    func listedBreakersOnly() throws {
        let breakers = [CircuitBreaker("limits")]

        let sut = try CircuitBreakersPlugin(client: FlagClient(vendors: []), breakers: breakers)

        #expect(sut.breakers == breakers)
    }
}
#endif
