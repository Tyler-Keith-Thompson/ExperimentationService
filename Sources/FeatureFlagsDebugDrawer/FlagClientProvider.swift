// DebugDrawer is on Apple platforms alone; on Linux this module builds empty, so the package still does.
#if canImport(SwiftUI)
import Afluent
import AsyncAlgorithms
import DebugDrawerFeatureFlagsPlugin
import FeatureFlags
import LinkerSetsRuntime
import os

/// The adapter between DebugDrawer's Feature Flags plugin and a `FlagClient`: it
/// lists the flags and experiments the app registers, or the ones it is given, each with the value
/// the app reads and why, and sets and removes their overrides through the client.
///
/// A client keeps no list of the flags an app declares, so the app registers an ``Entry`` for each
/// one with LinkerSets' `@LinkerSetEntry(kind: 0x6573_666C)`, and ``init(client:context:)`` finds
/// every one in the modules the app links:
///
/// ```swift
/// extension FlagClientProvider.Entry {
///     @LinkerSetEntry(kind: 0x6573_666C)  // "esfl"
///     static let newCheckout = Self.flag(Checkout.newCheckout, title: "New checkout")
/// }
///
/// let provider = try FlagClientProvider(client: client)
/// DebugDrawer.shared.installFeatureFlags(provider: provider)
/// ```
///
/// ``init(client:entries:context:)`` lists the entries it is given instead.
///
/// Each flag's live value is what it would have without its override, and its detail line says
/// why it has the value the app reads. An override goes through
/// `FlagClient.setOverride(_:for:)`, so one the flag's type can't hold, such as a
/// fraction for a whole-number flag or a variant the experiment doesn't have, is dropped and the
/// flag keeps the value it had.
///
/// An open drawer's rows update on their own: ``changes`` tells the drawer each time a vendor, an
/// override, a lock or a circuit breaker changes what a row shows.
public struct FlagClientProvider: FeatureFlagProvider, Sendable {
    private static let logger = Logger(subsystem: "FeatureFlagsDebugDrawer", category: "FlagClientProvider")

    /// The error thrown when two entries share a key.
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

    /// A provider listing every entry the app registers, evaluated by `client` for `context`.
    ///
    /// An entry is registered by a static property or a global marked
    /// `@LinkerSetEntry(kind: 0x6573_666C)` (`"esfl"`, from LinkerSets) whose value is an ``Entry``,
    /// in any module the app links. The provider lists them by title, or key where an entry has
    /// none, ignoring case, then by key. The registrations are read once, here. A record of that
    /// kind holding another type is left out, with a notice in the unified log.
    ///
    /// - Parameters:
    ///   - client: The client whose flags the drawer shows and overrides.
    ///   - context: Who and what the flags are evaluated for.
    /// - Throws: ``DuplicateKey`` when two registered entries share a key, as the drawer tells flags
    ///   apart by key.
    /// - Complexity: O(*n* log *n*) in the registered entries, after a read that is O(*m*) in the
    ///   linker-set records of every kind the app links.
    public init(client: FlagClient, context: EvaluationContext = EvaluationContext()) throws(DuplicateKey) {
        try self.init(client: client, entries: Entry.registered, context: context)
    }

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

    /// Yields each time what the drawer shows for an entry changes on its own: its live value, the
    /// value the app reads, or why it has that value, such as when a vendor loads or the app sets
    /// an override, locks a flag or trips a breaker.
    ///
    /// Each read returns a new stream, which listens to the client's vendors, overrides, locks and
    /// breakers from that read on. A change that leaves every row as it was yields nothing, and
    /// yields that come faster than the drawer reads them are kept as one. The stream finishes
    /// when every source's changes end or one of them throws; with the in-memory stores that
    /// never happens, so it runs until its iteration is cancelled, which stops the listening.
    ///
    /// - Complexity: Three evaluations per entry for each burst of changes the drawer hasn't yet
    ///   been told of, however many keys it holds.
    public var changes: AsyncStream<Void> {
        // Listen to every source before reading the rows, so a change made in between is heard.
        // Every source is listened to, not only the keys the entries hold, since a guarding
        // breaker's vendor key and another subject's locks are worked out by the client; the
        // rows are compared instead, so a change that shows nothing new yields nothing.
        let sources = client.vendors.map { AsyncIteratorSequence($0.changes.makeAsyncIterator()).changeSignals } + [
            AsyncIteratorSequence(client.overrides.changes.makeAsyncIterator()).changeSignals,
            AsyncIteratorSequence(client.locks.changes.makeAsyncIterator()).changeSignals,
            AsyncIteratorSequence(client.breakers.changes.makeAsyncIterator()).changeSignals
        ]
        let shownAtRead = rows
        // Signals are coalesced before any row is computed: a vendor's fetch or a clear-all reports
        // one key per flag, and the rows are worked out once for the burst rather than once per
        // key. A signal that comes while the rows are being worked out waits in the one slot, so
        // the last state is still compared. The sources are interleaved as FlagClient's streams
        // interleave theirs (FlagClient.swift says why): Afluent's flatMap reads each in a child
        // task and cancels them all when the merging task is cancelled.
        let merged = sources.async.flatMap(maxSubscriptions: .unlimited) { $0 }
        let (signals, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let merging = Task {
            do {
                for try await _ in merged {
                    signal.yield()
                }
            } catch is CancellationError {
                // Cancelling the stream's iteration ends the listening; nothing went wrong.
            } catch {
                // The drawer then reads the provider only when it asks, as it does for a provider
                // that reports no changes, so the log says why the rows stopped updating.
                Self.logger.error("A source of the client's changes threw, so the drawer's rows stop updating on their own")
            }
            signal.finish()
        }
        // The drawer only needs to know that something changed, so one waiting yield is enough.
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let listening = Task {
            var shown = shownAtRead
            for await _ in signals {
                let now = rows
                if now != shown {
                    shown = now
                    continuation.yield()
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in
            merging.cancel()
            listening.cancel()
        }
        return stream
    }

    /// What the drawer shows for each entry: the flag as ``flags()`` lists it, and the value the
    /// app reads.
    private var rows: [Row] {
        zip(entries, flags()).map { entry, flag in Row(flag: flag, currentValue: entry.evaluate(client, context).value) }
    }

    private func entry(forKey key: String) -> Entry? {
        entries.first { $0.key == key }
    }
}

extension FlagClientProvider {
    /// A row as the drawer shows it, for telling when one changes.
    fileprivate struct Row: Equatable, Sendable {
        let flag: DebugDrawerFeatureFlagsPlugin.FeatureFlag
        let currentValue: FeatureFlagValue
    }
}

extension AsyncIteratorSequence where Base: Sendable, Element: Sendable {
    /// One element for each of the source's, saying only that it changed.
    fileprivate var changeSignals: AnyAsyncSequence<Void> {
        map { _ in }.eraseToAnyAsyncSequence()
    }
}

extension FlagClientProvider.Entry {
    private static let logger = Logger(subsystem: "FeatureFlagsDebugDrawer", category: "FlagClientProvider.Entry")

    /// Every entry registered under kind `"esfl"`, in display order.
    fileprivate static var registered: [Self] {
        inDisplayOrder(LinkerSet<Self>(kind: .flagClientProviderEntries).records.compactMap(registeredEntry))
    }

    /// The entry `record` holds, or `nil` for a record of the kind holding another type.
    private static func registeredEntry(_ record: LinkerSetRecord) -> Self? {
        do {
            return try record.value(as: Self.self)
        } catch .typeMismatch {
            // Nothing stops another library from picking the same number, so a stranger's record is
            // left out rather than thrown over; the notice tells an app whose own registration has
            // the wrong type why it is missing from the drawer.
            logger.notice("A record of kind \"esfl\" holds another type than FlagClientProvider.Entry, so the drawer leaves it out")
            return nil
        } catch {
            // `records` already leaves out empty slots and records of an unknown layout, the other errors.
            return nil
        }
    }
}
#endif
