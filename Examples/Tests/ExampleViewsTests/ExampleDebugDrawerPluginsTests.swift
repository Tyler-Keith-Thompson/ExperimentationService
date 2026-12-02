// The tests run on the Mac, in debug builds: Linux builds this target without DebugDrawer, and in
// release DebugDrawer's plugins are stand-ins that do nothing.
// Each test installs or registers one of the example's plugins in a drawer of its own, as the app
// does in DebugDrawer.shared, keeping the drawer's saved state and any overrides in a defaults suite
// of its own. It acts through the plugin's view as a person would, or stores an override as the
// last launch did, and reads the example screen's next state.
#if os(macOS) && DEBUG
import DebugDrawer
import DebugDrawerFeatureFlagsPlugin
import ExampleViews
import FeatureFlags
import FeatureFlagsDebugDrawer
import Foundation
import SwiftUI
import Testing
import ViewInspector

@MainActor
@Suite("The example's debug drawer plugins", .serialized, .timeLimit(.minutes(1)))
struct ExampleDebugDrawerPluginsTests {
    @Test("Turning the new checkout's switch off in the Feature Flags plugin shows the classic checkout and stores the override")
    func overrideNewCheckout() async throws {
        let suite = "ExampleDebugDrawerPluginsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = UserDefaultsFeatureFlagOverrideStorage(defaults: defaults)
        let client = try FlagClient.example()
        let drawer = DebugDrawer(defaults: defaults)
        drawer.installFeatureFlags(provider: try FlagClientProvider.example(client: client), storage: storage)
        let plugin = try #require(drawer.globalPlugins.first { $0.id == "FeatureFlagsPlugin" })
        let expectedBefore: ExampleViewState? = .ready(newCheckout: .on, checkoutLayout: .singlePage)
        let expectedAfter: ExampleViewState? = .ready(newCheckout: .off, checkoutLayout: .singlePage)
        let expectedStored: [String: FeatureFlagValue] = ["new-checkout": .bool(false)]
        var iterator = client.exampleViewStates().makeAsyncIterator()
        let actualBefore = try await iterator.next()

        try plugin.body.inspect()
            .find(ViewType.Toggle.self) { try $0.labelView().text().string() == "New checkout" }
            .tap()
        let actualAfter = try await iterator.next()

        let actualStored = storage.overrides()
        drawer.unregisterGlobal(id: plugin.id)
        #expect(actualBefore == expectedBefore)
        #expect(actualAfter == expectedAfter)
        #expect(actualStored == expectedStored)
    }

    @Test("An override the Feature Flags plugin stored applies as the plugin is installed")
    func storedOverride() async throws {
        let suite = "ExampleDebugDrawerPluginsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = UserDefaultsFeatureFlagOverrideStorage(defaults: defaults)
        storage.setOverride(.string("stepped"), forKey: "checkout-layout")
        let client = try FlagClient.example()
        let drawer = DebugDrawer(defaults: defaults)
        let expected: ExampleViewState? = .ready(newCheckout: .on, checkoutLayout: .stepped)
        var iterator = client.exampleViewStates().makeAsyncIterator()
        _ = try await iterator.next()

        drawer.installFeatureFlags(provider: try FlagClientProvider.example(client: client), storage: storage)
        let actual = try await iterator.next()

        drawer.unregisterGlobal(id: "FeatureFlagsPlugin")
        #expect(actual == expected)
    }

    @Test("Tripping payments in the Circuit Breakers plugin shuts the new checkout off")
    func tripPayments() async throws {
        let suite = "ExampleDebugDrawerPluginsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = try FlagClient.example()
        let drawer = DebugDrawer(defaults: defaults)
        drawer.registerGlobal(try CircuitBreakersPlugin.example(client: client))
        let plugin = try #require(drawer.globalPlugins.first { $0.id == "FeatureFlagsDebugDrawer.CircuitBreakersPlugin" })
        let expected: ExampleViewState? = .ready(newCheckout: .shutOff, checkoutLayout: .singlePage)
        var iterator = client.exampleViewStates().makeAsyncIterator()
        _ = try await iterator.next()

        try plugin.body.inspect()
            .find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Trip payments by override" }
            .tap()
        let actual = try await iterator.next()

        drawer.unregisterGlobal(id: plugin.id)
        #expect(actual == expected)
    }
}
#endif
