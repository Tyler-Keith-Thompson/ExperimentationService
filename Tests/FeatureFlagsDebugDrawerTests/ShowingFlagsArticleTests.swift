// The startup sample of the Showing flags in DebugDrawer article
// (FeatureFlagsDebugDrawer.docc/ShowingFlagsInDebugDrawer.md), copied verbatim, so the article
// cannot drift from the code; its registrations are in ShowingFlagsArticleDeclarations.swift. The
// sample installs the plugins in the shared drawer, as an app does, so the test removes them
// afterwards. The tests run on the Mac; Linux builds this target empty, without DebugDrawer.
#if os(macOS)
import DebugDrawer
import DebugDrawerFeatureFlagsPlugin
import FeatureFlags
import FeatureFlagsDebugDrawer
import Testing
import ViewInspector

// The only suite allowed to use DebugDrawer.shared: the article's sample does; others make their own.
@MainActor
@Suite("Showing flags in DebugDrawer article", .serialized, .timeLimit(.minutes(1)))
struct ShowingFlagsArticleTests {
    @Test("The article's registered flag, experiment and breaker are in the shared drawer's plugins, with no list")
    func registrations() throws {
        let expectedTitles = ["Circuit Breakers", "Feature Flags"]
        let expectedFlag = "New checkout"
        let expectedExperiment = "Checkout layout"
        let expectedBreaker = "Trip payments by override"

        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let flags = try FlagClientProvider(client: client)
        let breakers = try CircuitBreakersPlugin(client: client)
        DebugDrawer.shared.installFeatureFlags(provider: flags)
        DebugDrawer.shared.registerGlobal(breakers)
        defer {
            DebugDrawer.shared.unregisterGlobal(id: "FeatureFlagsPlugin")
            DebugDrawer.shared.unregisterGlobal(id: breakers.id)
        }

        let plugins = DebugDrawer.shared.globalPlugins.filter { [breakers.id, "FeatureFlagsPlugin"].contains($0.id) }
        let actualTitles = plugins.map(\.title).sorted()
        let flagsView = try #require(plugins.first { $0.id == "FeatureFlagsPlugin" }).body.inspect()
        let actualFlag = try flagsView.find(ViewType.Toggle.self) { try $0.labelView().text().string() == expectedFlag }
            .labelView().text().string()
        let actualExperiment = try flagsView.find(text: expectedExperiment).string()
        let actualBreaker = try breakers.body.inspect()
            .find(ViewType.Button.self) { try $0.accessibilityLabel().string() == expectedBreaker }
            .accessibilityLabel().string()

        #expect(actualTitles == expectedTitles)
        #expect(actualFlag == expectedFlag)
        #expect(actualExperiment == expectedExperiment)
        #expect(actualBreaker == expectedBreaker)
    }
}
#endif
