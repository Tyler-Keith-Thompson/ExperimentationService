import Afluent
import Synchronization

// A class rather than a struct over shared storage: a struct's copies would share their updates,
// which no reader of a value type expects. The locks sit behind a Mutex because a client reads
// them from the synchronous `evaluation(of:in:)`, so an actor's hops would make it async; switch
// to an actor if an update ever has to await. The keys go out through a PassthroughSubject, which
// fans each one out to every listener subscribed at the time.
//
// The locks are grouped by subject rather than kept flat under their LockKey, so ending a
// subject's session removes its locks without walking every other subject's, and a subject with
// no locks left takes no room.

/// A lock store that keeps its locks in memory, for the life of the process: the store a
/// ``FlagClient`` has unless it is given another.
///
/// ```swift
/// let locks = InMemoryLockStore([LockKey(flagKey: "new-checkout", targetingKey: "user-42"): .value(.bool(true))])
/// locks.removeAll(forTargetingKey: "user-42")
/// ```
///
/// It keeps every lock until it is removed, so a server that evaluates for many subjects removes
/// each subject's locks when its session ends, with ``removeAll(forTargetingKey:)`` or
/// ``FlagClient/unlockAll(in:)``.
///
/// Its locks change in place, and every holder of the store sees the change, so it is a class.
/// Its ``changes`` never end.
public final class InMemoryLockStore: LockStore {
    private let storage: Mutex<[String?: [String: LockedValue]]>
    private let changedKeys = PassthroughSubject<LockKey>()

    /// The key of each lock updated or removed, from when an iterator is made.
    public var changes: AnyAsyncSequence<LockKey> {
        changedKeys.eraseToAnyAsyncSequence()
    }

    /// A store holding `locks`.
    ///
    /// - Parameter locks: The locked value of each flag, by flag key and subject.
    public init(_ locks: [LockKey: LockedValue] = [:]) {
        // `uniqueKeysWithValues` can't trap: `locks` has one entry per LockKey, so a subject's
        // group has one per flag key.
        storage = Mutex(Dictionary(grouping: locks, by: \.key.targetingKey).mapValues { subjectLocks in
            Dictionary(uniqueKeysWithValues: subjectLocks.map { ($0.key.flagKey, $0.value) })
        })
    }

    /// The value the lock `key` holds, or `nil` when the store has no such lock.
    ///
    /// - Complexity: O(1) on average.
    public func value(for key: LockKey) -> LockedValue? {
        storage.withLock { $0[key.targetingKey]?[key.flagKey] }
    }

    /// Locks a flag for a subject at `value` from now on, and reports `key` through ``changes``.
    ///
    /// - Parameters:
    ///   - value: The flag's locked value.
    ///   - key: The flag's key and the subject's targeting key.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    public func updateValue(_ value: LockedValue, for key: LockKey) {
        storage.withLock { $0[key.targetingKey, default: [:]][key.flagKey] = value }
        changedKeys.send(key)
    }

    /// Removes the lock `key`, and reports `key` through ``changes``.
    ///
    /// - Parameter key: The flag's key and the subject's targeting key.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    public func removeValue(for key: LockKey) {
        storage.withLock { locks in
            locks[key.targetingKey]?[key.flagKey] = nil
            if locks[key.targetingKey]?.isEmpty == true {
                locks[key.targetingKey] = nil
            }
        }
        changedKeys.send(key)
    }

    /// Removes every lock of the subject `targetingKey`, and reports each key it removed through
    /// ``changes``, in order of flag key.
    ///
    /// - Parameter targetingKey: The subject's targeting key, or `nil` for the anonymous subject.
    /// - Complexity: O(*k* log *k*) for the subject's *k* locks, plus one step per key per listener
    ///   to ``changes``.
    public func removeAll(forTargetingKey targetingKey: String?) {
        let removed = storage.withLock { locks in
            locks.removeValue(forKey: targetingKey).map { $0.keys.sorted() } ?? []
        }
        for flagKey in removed {
            changedKeys.send(LockKey(flagKey: flagKey, targetingKey: targetingKey))
        }
    }

    /// Removes every lock, and reports each key it removed through ``changes``: the anonymous
    /// subject's first, then each subject's in order of targeting key, each in order of flag key.
    ///
    /// - Complexity: O(*n* log *n*) for *n* locks, plus one step per key per listener to
    ///   ``changes``.
    public func removeAll() {
        let removed = storage.withLock { locks in
            let keys = locks.flatMap { targetingKey, subjectLocks in
                subjectLocks.keys.map { LockKey(flagKey: $0, targetingKey: targetingKey) }
            }
            locks.removeAll()
            return keys.sorted(by: LockKey.precedes)
        }
        for key in removed {
            changedKeys.send(key)
        }
    }
}

extension LockKey {
    /// Whether `first` comes before `second`: the anonymous subject first, then by targeting key,
    /// then by flag key.
    fileprivate static func precedes(_ first: LockKey, _ second: LockKey) -> Bool {
        guard first.targetingKey != second.targetingKey else {
            return first.flagKey < second.flagKey
        }
        guard let firstSubject = first.targetingKey else {
            return true
        }
        guard let secondSubject = second.targetingKey else {
            return false
        }
        return firstSubject < secondSubject
    }
}
