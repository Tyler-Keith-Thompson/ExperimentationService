#if canImport(ConfigCat)
import FeatureFlags
import Synchronization

// ConfigCat evaluates on the device, for whatever context each resolve names, so one key can have
// as many answers as contexts it is asked for in. A snapshot follows each key and context it has
// been asked for, and diffs those; a key goes out when any of its contexts' answers changed. The
// followed pairs grow with the contexts an app resolves in, which for a client app is its user and
// a few more.
//
// The status shares the followed pairs' lock, and the SDK is read under it, so that resolving and
// a load's end each happen whole. Otherwise a key resolved while a load ends could be followed
// after the load had re-sent the keys it held, and its consumer would never hear of the load.
// Reading the SDK under the lock is safe: its reads take only its own locks, and the SDK calls
// nothing of the vendor's that takes this one (its config-changed hook only sets a flag). A Mutex
// rather than an actor, as resolving is synchronous.

/// Where a service's values stand: the latest load's status, the context of the latest start, and
/// the keys and contexts resolved through the service, each with the answer it was last announced
/// with.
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
    var status: ConfigCatVendor.Status {
        state.withLock { $0.status }
    }

    /// The answer `read` gives for `key` in `context`, and follows them from then on, unless they
    /// are already followed.
    ///
    /// An empty context stands for the context of the latest start, so `read` is given that one.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - context: The context, as the caller gave it.
    ///   - read: Reads the SDK's answer for a key in a context. It runs while the snapshot's lock
    ///     is held.
    /// - Returns: The answer.
    /// - Throws: `VendorError.notReady` before a load finishes and `VendorError.failed` after one
    ///   failed with nothing to answer from; `key` is followed even then, so its consumer hears
    ///   when a load gives it a value.
    func resolve(
        _ key: String,
        in context: EvaluationContext,
        reading read: (String, EvaluationContext) -> FlagValue?
    ) throws(VendorError) -> FlagValue? {
        try state.withLock { state throws(VendorError) in
            let followed = Followed(key: key, context: context)
            if let error = state.status.vendorError {
                state.follow(followed, answering: nil)
                throw error
            }
            let value = read(key, state.evaluated(context))
            state.follow(followed, answering: value)
            return value
        }
    }

    /// Makes `context` the one an empty context stands for.
    func start(for context: EvaluationContext) {
        state.withLock { $0.startContext = context }
    }

    /// Reads every followed key in its context again with `read`, and announces those whose
    /// answer changed in any of them.
    ///
    /// - Parameter read: Reads the SDK's answer for a key in a context. It runs while the
    ///   snapshot's lock is held.
    /// - Complexity: O(*n* log *n*) in the number of followed keys and contexts, plus a read of
    ///   each.
    func update(reading read: (String, EvaluationContext) -> FlagValue?) {
        state.withLock { state in
            var changed = Set<String>()
            for followed in Array(state.values.keys) {
                let value = read(followed.key, state.evaluated(followed.context))
                if state.values[followed] != value {
                    changed.insert(followed.key)
                }
                state.values.updateValue(value, forKey: followed)
            }
            if !changed.isEmpty {
                announce(changed.sorted())
            }
        }
    }

    /// Sets ``status`` to how a load ended, and announces every followed key when `announcingAll`
    /// or when the vendor starts or stops answering.
    ///
    /// - Parameters:
    ///   - status: Where the values stand after the load.
    ///   - announcingAll: Whether every followed key goes out whatever the status.
    /// - Complexity: O(*n* log *n*) in the number of followed keys and contexts.
    func record(_ status: ConfigCatVendor.Status, announcingAll: Bool) {
        state.withLock { state in
            let previous = state.status
            state.status = status
            if announcingAll || previous.answers != status.answers, !state.values.isEmpty {
                announce(Set(state.values.keys.map(\.key)).sorted())
            }
        }
    }
}

extension ValueSnapshot {
    /// A key, and the context it was resolved in, as the caller gave it.
    private struct Followed: Hashable {
        let key: String
        let context: EvaluationContext
    }

    /// The status, the latest start's context and the followed keys, which change together.
    private struct State {
        var status = ConfigCatVendor.Status.notLoaded
        var startContext = EvaluationContext()
        var values: [Followed: FlagValue?] = [:]

        /// The context a resolve in `context` evaluates for: the latest start's for an empty one.
        func evaluated(_ context: EvaluationContext) -> EvaluationContext {
            context == EvaluationContext() ? startContext : context
        }

        /// Follows `followed`, whose answer is `value`, unless it is already followed.
        mutating func follow(_ followed: Followed, answering value: FlagValue?) {
            // Not overwritten: the answer held is the one the key's consumers were last told about,
            // which the next update diffs against. updateValue rather than the subscript, which
            // would drop the key for a nil answer.
            if values.index(forKey: followed) == nil {
                values.updateValue(value, forKey: followed)
            }
        }
    }
}

extension ConfigCatVendor.Status {
    /// What resolving throws instead of answering from the SDK's config, or `nil` when it answers:
    /// `notReady` before a load finishes, `failed` after one failed.
    fileprivate var vendorError: VendorError? {
        switch self {
        case .notLoaded: .notReady
        case .failed: .failed
        case .ready, .stale: nil
        }
    }

    /// Whether the vendor answers from the SDK's config, rather than throwing `VendorError`.
    fileprivate var answers: Bool {
        vendorError == nil
    }
}
#endif
