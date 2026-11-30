import Afluent
import Synchronization

// A class rather than a struct over shared storage: a struct's copies would share their updates,
// which no reader of a value type expects. The locks sit behind a Mutex because a client reads
// them from the synchronous `evaluation(of:in:)`, so an actor's hops would make it async; switch
// to an actor if an update ever has to await. The keys go out through a PassthroughSubject, which
// fans each one out to every listener subscribed at the time.

/// A lock store that keeps its locks in memory, for the life of the process: the store a
/// ``FlagClient`` has unless it is given another.
///
/// ```swift
/// let locks = InMemoryLockStore(["new-checkout": .value(.bool(true))])
/// locks.removeValue(forKey: "new-checkout")
/// ```
///
/// Its locks change in place, and every holder of the store sees the change, so it is a class.
/// Its ``changes`` never end.
public final class InMemoryLockStore: LockStore {
    private let storage: Mutex<[String: LockedValue]>
    private let changedKeys = PassthroughSubject<String>()

    /// The key of each flag whose lock is updated or removed, from when an iterator is made.
    public var changes: AnyAsyncSequence<String> {
        changedKeys.eraseToAnyAsyncSequence()
    }

    /// A store holding `locks`.
    ///
    /// - Parameter locks: The locked value of each flag, by key.
    public init(_ locks: [String: LockedValue] = [:]) {
        storage = Mutex(locks)
    }

    /// The value `key` is locked at, or `nil` when the store has no lock for it.
    ///
    /// - Complexity: O(1) on average.
    public func value(forKey key: String) -> LockedValue? {
        storage.withLock { $0[key] }
    }

    /// Locks `key` at `value` from now on, and reports `key` through ``changes``.
    ///
    /// - Parameters:
    ///   - value: The flag's locked value.
    ///   - key: The flag's key.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    public func updateValue(_ value: LockedValue, forKey key: String) {
        storage.withLock { $0[key] = value }
        changedKeys.send(key)
    }

    /// Removes the lock on `key`, and reports `key` through ``changes``.
    ///
    /// - Parameter key: The flag's key.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    public func removeValue(forKey key: String) {
        storage.withLock { $0[key] = nil }
        changedKeys.send(key)
    }

    /// Removes every lock, and reports each key it removed through ``changes``, in sorted order.
    ///
    /// - Complexity: O(*n* log *n*) for *n* locks, plus one step per key per listener to
    ///   ``changes``.
    public func removeAll() {
        let removed = storage.withLock { locks in
            let keys = locks.keys.sorted()
            locks.removeAll()
            return keys
        }
        for key in removed {
            changedKeys.send(key)
        }
    }
}
