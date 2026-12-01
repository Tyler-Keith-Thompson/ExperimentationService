// FeatureFlagsDebugDrawer builds empty where SwiftUI isn't, as on Linux. These read what the
// example's plugins list and need no drawer, so they run in release builds too.
#if canImport(SwiftUI)
import ExampleViews
import FeatureFlags
import FeatureFlagsDebugDrawer
import Testing

@MainActor
@Suite("What the example's debug drawer plugins list")
struct ExampleDebugDrawerListsTests {
    @Test("The Feature Flags plugin lists the new checkout flag and the checkout layout experiment")
    func listsFlags() throws {
        let client = try FlagClient.example()
        let sut = try FlagClientProvider.example(client: client)
        let expected = ["new-checkout", "checkout-layout"]

        let actual = sut.flags().map(\.key)

        #expect(actual == expected)
    }

    @Test("The Circuit Breakers plugin lists the payments breaker")
    func listsBreakers() throws {
        let client = try FlagClient.example()
        let expected = [CircuitBreaker.payments]

        let actual = try CircuitBreakersPlugin.example(client: client).breakers

        #expect(actual == expected)
    }
}
#endif
