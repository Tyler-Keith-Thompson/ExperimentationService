#if canImport(UnleashProxyClientSwift)
import Afluent
import Synchronization
import UnleashProxyClientSwift

// The SDK's poller stores each fetch's toggles through a StorageProvider, and this one is the
// change signal: it belongs to one poller, where the SDK's own "update" event goes through
// SwiftEventBus by name to every client in the process. The toggles sit behind a Mutex because
// the poller writes from URLSession's queue while a vendor reads synchronously. The diff runs
// under that lock, where the old and new toggles both are, so no task has to listen and compare.

/// The toggles of an ``_UnleashService``'s poller, with the name of each toggle a fetch changes
/// on ``changes``.
final class ToggleStorage: StorageProvider, Sendable {
    private let storage = Mutex<[String: Toggle]>([:])

    /// The name of each toggle a fetch adds, changes or removes, sorted within a fetch, from when
    /// an iterator is made.
    let changes = PassthroughSubject<String>()

    /// The toggles of the last fetch, by name.
    var toggles: [String: Toggle] {
        storage.withLock { $0 }
    }

    func set(values: [String: Toggle]) {
        // Sent under the lock, so two fetches landing at once can't interleave their names.
        storage.withLock { stored in
            let changed = stored.keysDiffering(from: values)
            stored = values
            for key in changed {
                // AFLU-90: a send that resumes a consumer while that consumer's task is being
                // cancelled can deadlock in Afluent's SubjectBroadcaster until the Afluent fix
                // ships. Nothing here cancels a consumer, and ending the sequence is the owner's
                // deinit, so only an app that cancels a task iterating `changes` mid-fetch is exposed.
                changes.send(key)
            }
        }
    }

    func value(key: String) -> Toggle? {
        storage.withLock { $0[key] }
    }

    // The poller clears just before it sets a fetch's toggles. Clearing here would let a reader
    // between the two see no toggles at all, and give flags their defaults for that moment;
    // `set(values:)` replaces every toggle anyway.
    func clear() {}
}

extension [String: Toggle] {
    // The same diff as OFREPVendor's, written again: an example adapter imports the library's
    // public API alone.
    /// The names whose toggle differs between `self` and `other`, present in one and not the other
    /// included, sorted.
    fileprivate func keysDiffering(from other: Self) -> [String] {
        Set(keys).union(other.keys).filter { self[$0] != other[$0] }.sorted()
    }
}
#endif
