#if canImport(SwiftUI)
import DebugDrawer
import FeatureFlags
import LinkerSetsRuntime
import os
import SwiftUI

/// A DebugDrawer plugin listing circuit breakers, each reset or tripped and by which sources, with a
/// button that trips or resets it by an override through a `FlagClient`, and Reset All.
///
/// The plugin trips and resets with `CircuitBreaker.Source.override` alone, so a
/// breaker that app code, its vendor flag or a health check tripped stays tripped after the
/// plugin resets it, and the row says which of them still holds it.
///
/// A client keeps no list of the breakers an app declares, so the app marks each one with
/// LinkerSets' `@LinkerSetEntry(kind: 0x6573_6362)`, and ``init(client:)`` finds every one in the
/// modules the app links. Register the plugin at startup:
///
/// ```swift
/// enum Breakers {
///     @LinkerSetEntry(kind: 0x6573_6362)  // "escb"
///     static let payments = CircuitBreaker("payments")
/// }
///
/// try DebugDrawer.shared.registerGlobal(CircuitBreakersPlugin(client: client))
/// ```
///
/// ``init(client:breakers:)`` lists the breakers it is given instead.
///
/// The list reads each breaker's state as it is shown and after each change it makes; Refresh
/// reads them again, for a breaker another source tripped or reset meanwhile.
public struct CircuitBreakersPlugin: DebugDrawerPlugin {
    /// The error thrown when two breakers share a name.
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

    /// A plugin listing every breaker the app registers, by name, tripped and reset through
    /// `client`.
    ///
    /// A breaker is registered by a static property or a global marked
    /// `@LinkerSetEntry(kind: 0x6573_6362)` (`"escb"`, from LinkerSets) whose value is a
    /// `CircuitBreaker`, in any module the app links. The registrations are read once, here. A
    /// record of that kind holding another type is left out, with a notice in the unified log.
    ///
    /// - Parameter client: The client whose breakers the plugin trips and resets.
    /// - Throws: ``DuplicateName`` when two registered breakers share a name, as a client keeps one
    ///   state per name.
    /// - Complexity: O(*n* log *n*) in the registered breakers, after a read that is O(*m*) in the
    ///   linker-set records of every kind the app links.
    public init(client: FlagClient) throws(DuplicateName) {
        try self.init(client: client, breakers: CircuitBreaker.registered)
    }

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

extension CircuitBreaker {
    private static let logger = Logger(subsystem: "FeatureFlagsDebugDrawer", category: "CircuitBreaker")

    /// Every breaker registered under kind `"escb"`, by name.
    fileprivate static var registered: [Self] {
        // Registrations come back in link order, which nobody chooses, so they are sorted by name,
        // which the plugin requires to be unique.
        LinkerSet<Self>(kind: .circuitBreakers).records.compactMap(registeredBreaker).sorted { $0.name < $1.name }
    }

    /// The breaker `record` holds, or `nil` for a record of the kind holding another type.
    private static func registeredBreaker(_ record: LinkerSetRecord) -> Self? {
        // The same few lines as FlagClientProvider.Entry's, kept apart so each type logs under its
        // own category with the type it expects.
        do {
            return try record.value(as: Self.self)
        } catch .typeMismatch {
            // Nothing stops another library from picking the same number, so a stranger's record is
            // left out rather than thrown over; the notice tells an app whose own registration has
            // the wrong type why it is missing from the drawer.
            logger.notice("A record of kind \"escb\" holds another type than CircuitBreaker, so the drawer leaves it out")
            return nil
        } catch {
            // `records` already leaves out empty slots and records of an unknown layout, the other errors.
            return nil
        }
    }
}
#endif
