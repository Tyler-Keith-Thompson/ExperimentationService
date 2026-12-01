#if canImport(PostHog)
import Synchronization

// The flags a service last reported, so each load's notification can say which keys it changed.
// The SDK calls its flag listeners on the main thread, and the diff runs there, under this lock
// where the old and new flags both are; a Mutex rather than an actor, as the listener is
// synchronous.

/// The flags an SDK instance held when its listener last ran, by key.
final class FlagSnapshot: Sendable {
    private let flags: Mutex<[String: PostHogFlag]>

    /// A snapshot of `flags`.
    init(_ flags: [String: PostHogFlag]) {
        self.flags = Mutex(flags)
    }

    /// Replaces the snapshot with `newFlags`.
    ///
    /// - Returns: The keys whose flag differs between the two, present in one and not the other
    ///   included, sorted.
    func replace(with newFlags: [String: PostHogFlag]) -> [String] {
        flags.withLock { flags in
            // The same diff as OFREPVendor's, written again: an example adapter imports the
            // library's public API alone.
            defer { flags = newFlags }
            return Set(flags.keys).union(newFlags.keys).filter { flags[$0] != newFlags[$0] }.sorted()
        }
    }
}
#endif
