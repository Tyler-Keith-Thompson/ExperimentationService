#if canImport(Statsig)
import FeatureFlags
import Synchronization

// Statsig's initialize response names gates and configs by a hash of their names, so the SDK can't
// list the keys it holds: it can only look a name up. So a service diffs the keys it has been asked
// for, which are the ones anyone listens to.
//
// The status shares the keys' lock, and the SDK is read under it, so that resolving, the SDK's
// listener and a load's end each happen whole. Otherwise a key resolved while a load ends could be
// followed after the load had re-sent the keys it held, or after the listener had read them, and
// its consumer would never hear of the load. Reading the SDK under the lock is safe: its reads
// wait only on its own store queue, whose work never waits on this lock or the main thread. A
// Mutex rather than an actor, as the SDK calls its listener synchronously, on the main thread.

/// Where a service's values stand: the latest load's status, and the keys resolved through the
/// service, each with the answer it was last announced with.
final class ValueSnapshot: Sendable {
    private let state = Mutex(State())
    private let announce: @Sendable ([String]) -> Void

    /// A snapshot that hands the keys whose answers may have changed to `announce`.
    ///
    /// - Parameter announce: Called with the keys, sorted, while the snapshot's lock is held, so the
    ///   calls come in the order of the changes. It must neither block nor call back into the
    ///   snapshot.
    init(announcing announce: @escaping @Sendable ([String]) -> Void) {
        self.announce = announce
    }

    /// Where the values stand after the latest load.
    var status: StatsigVendor.Status {
        state.withLock { $0.status }
    }

    /// The answer `read` gives for `key`, and follows `key` from then on, unless it is already
    /// followed.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - read: Reads the SDK's answer for a key. It runs while the snapshot's lock is held.
    /// - Returns: The answer.
    /// - Throws: `VendorError.notReady` before a load finishes and `VendorError.failed` after one
    ///   failed with nothing to answer from; `key` is followed even then, so its consumer hears
    ///   when a load gives it a value.
    func resolve(_ key: String, reading read: (String) -> FlagValue?) throws(VendorError) -> FlagValue? {
        try state.withLock { state throws(VendorError) in
            if let error = state.status.vendorError {
                state.follow(key, answering: nil)
                throw error
            }
            let value = read(key)
            state.follow(key, answering: value)
            return value
        }
    }

    /// Reads every followed key again with `read`, and announces those whose answer changed.
    ///
    /// - Parameter read: Reads the SDK's answer for a key. It runs while the snapshot's lock is
    ///   held.
    /// - Complexity: O(*n* log *n*) in the number of followed keys, plus a read of each.
    func update(reading read: (String) -> FlagValue?) {
        state.withLock { state in
            // The same diff as OFREPVendor's, written again: an example adapter imports the
            // library's public API alone.
            let changed = state.values.keys.sorted().filter { key in
                let value = read(key)
                defer { state.values.updateValue(value, forKey: key) }
                return state.values[key] != value
            }
            if !changed.isEmpty {
                announce(changed)
            }
        }
    }

    /// Sets ``status`` to how a load ended, and announces every followed key when `announcingAll`
    /// or when the vendor starts or stops answering.
    ///
    /// - Parameters:
    ///   - status: Where the values stand after the load.
    ///   - announcingAll: Whether every followed key goes out whatever the status.
    /// - Complexity: O(*n* log *n*) in the number of followed keys.
    func record(_ status: StatsigVendor.Status, announcingAll: Bool) {
        state.withLock { state in
            let previous = state.status
            state.status = status
            if announcingAll || previous.answers != status.answers, !state.values.isEmpty {
                announce(state.values.keys.sorted())
            }
        }
    }
}

extension ValueSnapshot {
    /// The status and the followed keys, which change together.
    private struct State {
        var status = StatsigVendor.Status.notLoaded
        var values: [String: FlagValue?] = [:]

        /// Follows `key`, whose answer is `value`, unless it is already followed.
        mutating func follow(_ key: String, answering value: FlagValue?) {
            // Not overwritten: the answer held is the one the key's consumers were last told about,
            // which the next update diffs against. updateValue rather than the subscript, which
            // would drop the key for a nil answer.
            if values.index(forKey: key) == nil {
                values.updateValue(value, forKey: key)
            }
        }
    }
}

extension StatsigVendor.Status {
    /// What resolving throws instead of answering from the SDK's values, or `nil` when it answers:
    /// `notReady` before a load finishes, `failed` after one failed.
    fileprivate var vendorError: VendorError? {
        switch self {
        case .notLoaded: .notReady
        case .failed: .failed
        case .ready, .stale: nil
        }
    }

    /// Whether the vendor answers from the SDK's values, rather than throwing `VendorError`.
    fileprivate var answers: Bool {
        vendorError == nil
    }
}
#endif
