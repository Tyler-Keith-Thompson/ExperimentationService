// DebugDrawer is on Apple platforms alone; on Linux this module builds empty, so the package still does.
#if canImport(SwiftUI)
import DebugDrawerFeatureFlagsPlugin
import FeatureFlags

/// The adapter between DebugDrawer's Feature Flags plugin and a `FlagClient`: it
/// lists the flags and experiments it is given, each with the value the app reads and why, and
/// sets and removes their overrides through the client.
///
/// A client keeps no list of the flags an app declares, so the provider is given them as
/// ``Entry`` values. Install it with DebugDrawer's `installFeatureFlags(provider:storage:)`:
///
/// ```swift
/// let provider = try FlagClientProvider(client: client, entries: [
///     .flag(newCheckout, title: "New checkout"),
///     .experiment(checkoutLayout)
/// ])
/// DebugDrawer.shared.installFeatureFlags(provider: provider)
/// ```
///
/// Each flag's live value is what it would have without its override, and its detail line says
/// why it has the value the app reads. An override goes through
/// `FlagClient.setOverride(_:for:)`, so one the flag's type can't hold, such as a
/// fraction for a whole-number flag or a variant the experiment doesn't have, is dropped and the
/// flag keeps the value it had.
public struct FlagClientProvider: FeatureFlagProvider {
    /// The error ``init(client:entries:context:)`` throws when two entries share a key.
    public struct DuplicateKey: Error, Hashable, Sendable {
        /// The error.
        public init() {}
    }

    /// The client whose flags the drawer shows and overrides.
    public let client: FlagClient
    /// The flags and experiments the drawer lists, in order.
    public let entries: [Entry]
    /// Who and what the flags are evaluated for.
    public let context: EvaluationContext

    /// A provider listing `entries`, evaluated by `client` for `context`.
    ///
    /// - Parameters:
    ///   - client: The client whose flags the drawer shows and overrides.
    ///   - entries: The flags and experiments to list, in order.
    ///   - context: Who and what the flags are evaluated for.
    /// - Throws: ``DuplicateKey`` when two entries share a key, as the drawer tells flags apart by
    ///   key.
    public init(client: FlagClient, entries: [Entry], context: EvaluationContext = EvaluationContext()) throws(DuplicateKey) {
        guard Set(entries.map(\.key)).count == entries.count else {
            throw DuplicateKey()
        }
        self.client = client
        self.entries = entries
        self.context = context
    }

    /// Every entry as the drawer lists it: its live value, what the flag would be without its
    /// override, and a detail line saying why it has the value the app reads.
    ///
    /// - Complexity: Two evaluations per entry.
    public func flags() -> [DebugDrawerFeatureFlagsPlugin.FeatureFlag] {
        // The live value is the client's evaluation with no override: the same vendors, locks and
        // breakers over an empty override store.
        let live = FlagClient(vendors: client.vendors, locks: client.locks, breakers: client.breakers)
        return entries.map { entry in
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(
                key: entry.key,
                liveValue: entry.evaluate(live, context).value,
                title: entry.title,
                detail: entry.detail(reason: entry.evaluate(client, context).reason)
            )
        }
    }

    /// The value the app reads for `key`, or `nil` for a key no entry has.
    ///
    /// - Parameter key: The flag's key.
    /// - Returns: The client's value of the entry's flag.
    public func currentValue(forKey key: String) -> FeatureFlagValue? {
        entry(forKey: key)?.evaluate(client, context).value
    }

    /// Overrides the flag `key` with `value`, when the flag's type holds it; otherwise changes
    /// nothing.
    ///
    /// - Parameters:
    ///   - value: The override.
    ///   - key: The flag's key. A key no entry has changes nothing.
    public func setOverride(_ value: FeatureFlagValue, forKey key: String) {
        // The drawer's protocol can't hear a failure, and the row it draws shows the value the app
        // reads beside the override it stored, so a dropped override is visible there.
        try? entry(forKey: key)?.override(client, value)
    }

    /// Removes the override of the flag `key`, so the vendors answer for it again.
    ///
    /// - Parameter key: The flag's key. A key no entry has changes nothing.
    public func clearOverride(forKey key: String) {
        entry(forKey: key)?.removeOverride(client)
    }

    private func entry(forKey key: String) -> Entry? {
        entries.first { $0.key == key }
    }
}
#endif
