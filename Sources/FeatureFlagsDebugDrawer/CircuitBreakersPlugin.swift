#if canImport(SwiftUI)
import DebugDrawer
import FeatureFlags
import SwiftUI

/// A DebugDrawer plugin listing circuit breakers, each reset or tripped and by which sources, with a
/// button that trips or resets it by an override through a `FlagClient`, and Reset All.
///
/// The plugin trips and resets with `CircuitBreaker.Source.override` alone, so a
/// breaker that app code, its vendor flag or a health check tripped stays tripped after the
/// plugin resets it, and the row says which of them still holds it.
///
/// A client keeps no list of the breakers an app declares, so the plugin is given them. Register
/// it at startup:
///
/// ```swift
/// try DebugDrawer.shared.registerGlobal(CircuitBreakersPlugin(client: client, breakers: [payments]))
/// ```
///
/// The list reads each breaker's state as it is shown and after each change it makes; Refresh
/// reads them again, for a breaker another source tripped or reset meanwhile.
public struct CircuitBreakersPlugin: DebugDrawerPlugin {
    /// The error ``init(client:breakers:)`` throws when two breakers share a name.
    public struct DuplicateName: Error, Hashable, Sendable {
        /// The error.
        public init() {}
    }

    /// The plugin's title in the drawer.
    public let title = "Circuit Breakers"
    /// The group the drawer lists the plugin under, beside Feature Flags.
    public let category = "App"
    /// The plugin's SF Symbol.
    public let icon = "bolt.slash"
    /// The client whose breakers the plugin trips and resets.
    public let client: FlagClient
    /// The breakers the plugin lists, in order.
    public let breakers: [CircuitBreaker]

    /// A plugin listing `breakers`, tripped and reset through `client`.
    ///
    /// - Parameters:
    ///   - client: The client whose breakers the plugin trips and resets.
    ///   - breakers: The breakers to list, in order.
    /// - Throws: ``DuplicateName`` when two breakers share a name, as a client keeps one state per
    ///   name.
    public init(client: FlagClient, breakers: [CircuitBreaker]) throws(DuplicateName) {
        guard Set(breakers.map(\.name)).count == breakers.count else {
            throw DuplicateName()
        }
        self.client = client
        self.breakers = breakers
    }

    /// The breakers, each with its state and a button that trips or resets it by an override.
    public var body: some View {
        CircuitBreakersView(
            breakers: breakers,
            state: { [client] in client.state(of: $0) },
            onTrip: { [client] in client.trip($0, by: .override) },
            onReset: { [client] in client.reset($0, by: .override) }
        )
    }

    /// Reset every circuit breaker's override, found by "breakers", "circuit", "reset" and
    /// "override" too.
    public var actions: [DebugDrawerAction] {
        [
            DebugDrawerAction(
                "Reset every circuit breaker's override",
                keywords: ["breakers", "circuit", "reset", "override"]
            ) { [client, breakers] in
                for breaker in breakers {
                    client.reset(breaker, by: .override)
                }
            }
        ]
    }
}
#endif
