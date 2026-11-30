// The tests run on the Mac; Linux builds this target empty, without DebugDrawer.
// Each test installs DebugDrawer's Feature Flags plugin over a FlagClientProvider in a drawer of its
// own, its saved state and overrides in a defaults suite of its own, and acts through the plugin.
#if os(macOS)
import DebugDrawer
import DebugDrawerFeatureFlagsPlugin
import FeatureFlags
import FeatureFlagsDebugDrawer
import Foundation
import SwiftUI
import Testing
import ViewInspector

@MainActor
@Suite("Feature Flags plugin over a FlagClient", .serialized, .timeLimit(.minutes(1)))
struct FeatureFlagsPluginAdapterTests {
    @Test("Turning a flag's switch in the plugin overrides the FlagClient's value")
    func switchOverrides() throws {
        let suite = "FeatureFlagsPluginAdapterTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(false)]))
        let provider = try FlagClientProvider(client: client, entries: [.flag(newCheckout, title: "New checkout")])
        let drawer = DebugDrawer(defaults: defaults)
        drawer.installFeatureFlags(provider: provider, storage: UserDefaultsFeatureFlagOverrideStorage(defaults: defaults))
        let plugin = try #require(drawer.globalPlugins.first { $0.id == "FeatureFlagsPlugin" })
        let expected = FlagEvaluation(value: true, reason: .override)

        try plugin.body.inspect()
            .find(ViewType.Toggle.self) { try $0.labelView().text().string() == "New checkout" }
            .tap()

        let actual = client.evaluation(of: newCheckout)
        drawer.unregisterGlobal(id: plugin.id)
        #expect(actual == expected)
    }

    @Test("Clearing a flag's override in the plugin lets the FlagClient's vendor answer again")
    func clearOverride() throws {
        let suite = "FeatureFlagsPluginAdapterTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let retries = FeatureFlags.FeatureFlag("retries", default: 1)
        let client = FlagClient(vendor: StaticVendor(["retries": .int(3)], name: "remote"))
        let provider = try FlagClientProvider(client: client, entries: [.flag(retries, title: "Retries")])
        let storage = UserDefaultsFeatureFlagOverrideStorage(defaults: defaults)
        storage.setOverride(.number(5), forKey: "retries")
        let drawer = DebugDrawer(defaults: defaults)
        drawer.installFeatureFlags(provider: provider, storage: storage)
        let plugin = try #require(drawer.globalPlugins.first { $0.id == "FeatureFlagsPlugin" })
        let expected = FlagEvaluation(value: 3, reason: .resolved(by: "remote"))

        try plugin.body.inspect()
            .find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Clear override of Retries" }
            .tap()

        let actual = client.evaluation(of: retries)
        drawer.unregisterGlobal(id: plugin.id)
        #expect(actual == expected)
    }

    @Test("An override the drawer stored is applied to the FlagClient as the plugin installs, and removed as it uninstalls")
    func storedOverride() throws {
        let suite = "FeatureFlagsPluginAdapterTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let greeting = FeatureFlags.FeatureFlag("greeting", default: "Hi")
        let client = FlagClient(vendors: [])
        let provider = try FlagClientProvider(client: client, entries: [.flag(greeting)])
        let storage = UserDefaultsFeatureFlagOverrideStorage(defaults: defaults)
        storage.setOverride(.string("Hello"), forKey: "greeting")
        let drawer = DebugDrawer(defaults: defaults)
        let expectedInstalled = FlagEvaluation(value: "Hello", reason: .override)
        let expectedUninstalled = FlagEvaluation(value: "Hi", reason: .default)

        drawer.installFeatureFlags(provider: provider, storage: storage)
        let installed = client.evaluation(of: greeting)
        drawer.unregisterGlobal(id: "FeatureFlagsPlugin")
        let uninstalled = client.evaluation(of: greeting)

        #expect(installed == expectedInstalled)
        #expect(uninstalled == expectedUninstalled)
    }

    @Test("The plugin's row shows the reason the flag has its value")
    func showsReason() throws {
        let suite = "FeatureFlagsPluginAdapterTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)], name: "remote"))
        let provider = try FlagClientProvider(client: client, entries: [.flag(newCheckout)])
        let drawer = DebugDrawer(defaults: defaults)
        drawer.installFeatureFlags(provider: provider, storage: UserDefaultsFeatureFlagOverrideStorage(defaults: defaults))
        let plugin = try #require(drawer.globalPlugins.first { $0.id == "FeatureFlagsPlugin" })
        let expected = "Reason: resolved by remote"

        let actual = try plugin.body.inspect().find(text: expected).string()

        drawer.unregisterGlobal(id: plugin.id)
        #expect(actual == expected)
    }
}
#endif
