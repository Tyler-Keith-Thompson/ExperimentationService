#if canImport(SwiftUI)
import DebugDrawer
import FeatureFlags
import SwiftUI

/// A DebugDrawer plugin listing circuit breakers, each tripped or reset, with a button that trips
/// or resets it through a `FlagClient`, and Reset All.
///
/// A client keeps no list of the breakers an app declares, so the plugin is given them. Register
/// it at startup:
///
/// ```swift
/// try DebugDrawer.shared.registerGlobal(CircuitBreakersPlugin(client: client, breakers: [payments]))
/// ```
///
/// The list reads each breaker's state as it is shown and after each change it makes; Refresh
/// reads them again, for a breaker the app tripped or reset meanwhile.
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
        guard Set(breakers).count == breakers.count else {
            throw DuplicateName()
        }
        self.client = client
        self.breakers = breakers
    }

    /// The breakers, each with its state and a button that trips or resets it.
    public var body: some View {
        CircuitBreakersView(
            breakers: breakers,
            state: { [client] in client.state(of: $0) },
            onTrip: { [client] in client.trip($0) },
            onReset: { [client] in client.reset($0) }
        )
    }

    /// Reset every circuit breaker, found by "breakers" and "reset" too.
    public var actions: [DebugDrawerAction] {
        [
            DebugDrawerAction("Reset every circuit breaker", keywords: ["breakers", "circuit", "reset"]) { [client, breakers] in
                for breaker in breakers {
                    client.reset(breaker)
                }
            }
        ]
    }
}
#endif
