import Afluent
import Mockable

/// The values flags were locked at when a feature started, by flag key, so the feature keeps the
/// value it started with until it ends the lock.
///
/// A ``FlagClient`` asks its store after its overrides and before its vendor, and a locked flag
/// has its locked value for reason ``FlagEvaluation/Reason/locked``. The store holds
/// ``LockedValue``s, as it can't know a flag's type; ``FlagClient/lock(_:in:)`` captures them.
/// ``InMemoryLockStore`` keeps its locks for the life of the process; conform a type of your own
/// to keep them across launches.
@Mockable
public protocol LockStore: Sendable {
    /// The keys of flags whose lock was updated or removed, each as it changes.
    ///
    /// An iterator hears the changes made from its creation on. The sequence ends when the
    /// store's locks stop changing.
    var changes: AnyAsyncSequence<String> { get }

    /// The value the flag `key` is locked at, or `nil` when it isn't locked.
    ///
    /// - Parameter key: The flag's key.
    /// - Returns: The locked value, or `nil` when the flag isn't locked.
    func value(forKey key: String) -> LockedValue?

    /// Locks the flag `key` at `value` from now on, and reports `key` through ``changes``.
    ///
    /// - Parameters:
    ///   - value: The flag's locked value.
    ///   - key: The flag's key.
    func updateValue(_ value: LockedValue, forKey key: String)

    /// Removes the lock on the flag `key`, and reports `key` through ``changes``.
    ///
    /// - Parameter key: The flag's key.
    func removeValue(forKey key: String)

    /// Removes every lock, and reports each key it removed through ``changes``.
    func removeAll()
}
