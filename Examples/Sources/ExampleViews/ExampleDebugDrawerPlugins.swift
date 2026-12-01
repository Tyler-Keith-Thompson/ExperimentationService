// FeatureFlagsDebugDrawer builds empty where SwiftUI isn't, as on Linux.
#if canImport(SwiftUI)
import FeatureFlags
import FeatureFlagsDebugDrawer

extension FlagClientProvider {
    /// The Feature Flags plugin's adapter over the example's client: it lists the new checkout
    /// flag and the checkout layout experiment, and overrides them through `client`.
    ///
    /// - Parameter client: The client the example screen reads.
    /// - Returns: The adapter to hand DebugDrawer's `installFeatureFlags(provider:storage:)`.
    /// - Throws: `DuplicateKey` when two entries share a key.
    public static func example(client: FlagClient) throws(DuplicateKey) -> FlagClientProvider {
        try FlagClientProvider(client: client, entries: [
            .flag(.newCheckout, title: "New checkout", detail: "Shows the new checkout; off while payments is tripped"),
            .experiment(.checkoutLayout, title: "Checkout layout", detail: "The layout the checkout uses")
        ])
    }
}

extension CircuitBreakersPlugin {
    /// The Circuit Breakers plugin over the example's client: it lists the payments breaker, and
    /// trips and resets it through `client`.
    ///
    /// - Parameter client: The client the example screen reads.
    /// - Returns: The plugin to register with DebugDrawer's `registerGlobal(_:)`.
    /// - Throws: `DuplicateName` when two breakers share a name.
    public static func example(client: FlagClient) throws(DuplicateName) -> CircuitBreakersPlugin {
        try CircuitBreakersPlugin(client: client, breakers: [.payments])
    }
}
#endif
