import Afluent
import Mockable

/// The values flags were locked at when a feature started, each kept under its ``LockKey``, so the
/// feature keeps the value it started with until it ends the lock.
///
/// A ``FlagClient`` asks its store after its overrides and before its vendor, under the flag's key
/// and the targeting key of the context it evaluates for, and a locked flag has its locked value
/// for reason ``FlagEvaluation/Reason/locked``. So two subjects evaluated through one client never
/// see each other's locks. The store holds ``LockedValue``s, as it can't know a flag's type;
/// ``FlagClient/lock(_:in:)`` captures them. ``InMemoryLockStore`` keeps its locks for the life of
/// the process; conform a type of your own to keep them across launches.
@Mockable
public protocol LockStore: Sendable {
    /// The key of each lock updated or removed, as it changes.
    ///
    /// An iterator hears the changes made from its creation on. The sequence ends when the
    /// store's locks stop changing.
    var changes: AnyAsyncSequence<LockKey> { get }

    /// The value the lock `key` holds, or `nil` when there is no such lock.
    ///
    /// - Parameter key: The flag's key and the subject's targeting key.
    /// - Returns: The locked value, or `nil` when the flag isn't locked for that subject.
    func value(for key: LockKey) -> LockedValue?

    /// Locks a flag for a subject at `value` from now on, and reports `key` through ``changes``.
    ///
    /// - Parameters:
    ///   - value: The flag's locked value.
    ///   - key: The flag's key and the subject's targeting key.
    func updateValue(_ value: LockedValue, for key: LockKey)

    /// Removes the lock `key`, and reports `key` through ``changes``.
    ///
    /// - Parameter key: The flag's key and the subject's targeting key.
    func removeValue(for key: LockKey)

    /// Removes every lock of the subject `targetingKey`, and reports each key it removed through
    /// ``changes``.
    ///
    /// A server calls it when a subject's session ends, so the store doesn't keep the locks of
    /// every subject it has served.
    ///
    /// - Parameter targetingKey: The subject's targeting key, or `nil` for the anonymous subject.
    func removeAll(forTargetingKey targetingKey: String?)

    /// Removes every lock of every subject, and reports each key it removed through ``changes``.
    func removeAll()
}
