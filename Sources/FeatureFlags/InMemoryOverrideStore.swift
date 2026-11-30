import Afluent
import Synchronization

// A class rather than a struct over shared storage: a struct's copies would share their updates,
// which no reader of a value type expects. The overrides sit behind a Mutex because a client reads
// them from the synchronous `evaluation(of:in:)`, so an actor's hops would make it async; switch
// to an actor if an update ever has to await. The keys go out through a PassthroughSubject, which
// fans each one out to every listener subscribed at the time.

/// An override store that keeps its overrides in memory, for the life of the process: the store a
/// ``FlagClient`` has unless it is given another.
///
/// ```swift
/// let overrides = InMemoryOverrideStore(["new-checkout": .bool(true)])
/// overrides.removeValue(forKey: "new-checkout")
/// ```
///
/// Its overrides change in place, and every holder of the store sees the change, so it is a class.
/// Its ``changes`` never end.
public final class InMemoryOverrideStore: OverrideStore {
    private let storage: Mutex<[String: FlagValue]>
    private let changedKeys = PassthroughSubject<String>()

    /// The key of each flag whose override is updated or removed, from when an iterator is made.
    public var changes: AnyAsyncSequence<String> {
        changedKeys.eraseToAnyAsyncSequence()
    }

    /// A store holding `overrides`.
    ///
    /// - Parameter overrides: The override for each flag, by key.
    public init(_ overrides: [String: FlagValue] = [:]) {
        storage = Mutex(overrides)
    }

    /// The override for `key`, or `nil` when the store has none.
    ///
    /// - Complexity: O(1) on average.
    public func value(forKey key: String) -> FlagValue? {
        storage.withLock { $0[key] }
    }

    /// Overrides `key` with `value` from now on, and reports `key` through ``changes``.
    ///
    /// - Parameters:
    ///   - value: The flag's override.
    ///   - key: The flag's key.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    public func updateValue(_ value: FlagValue, forKey key: String) {
        storage.withLock { $0[key] = value }
        changedKeys.send(key)
    }

    /// Removes the override for `key`, and reports `key` through ``changes``.
    ///
    /// - Parameter key: The flag's key.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    public func removeValue(forKey key: String) {
        storage.withLock { $0[key] = nil }
        changedKeys.send(key)
    }

    /// Removes every override, and reports each key it removed through ``changes``, in sorted
    /// order.
    ///
    /// - Complexity: O(*n* log *n*) for *n* overrides, plus one step per key per listener to
    ///   ``changes``.
    public func removeAll() {
        let removed = storage.withLock { overrides in
            let keys = overrides.keys.sorted()
            overrides.removeAll()
            return keys
        }
        for key in removed {
            changedKeys.send(key)
        }
    }
}
