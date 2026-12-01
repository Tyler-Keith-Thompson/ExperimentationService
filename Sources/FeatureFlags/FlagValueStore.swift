import Afluent
import Synchronization

// Rejected: `Vendor.changes` as `some AsyncSequence` (an associated type, which breaks
// `any Vendor`), and re-exporting all of Afluent (its whole API in every importer's namespace).
//
// A class rather than a struct over shared storage: a struct's copies would share their updates,
// which no reader of a value type expects. The values sit behind a Mutex because a vendor's
// `resolve` is synchronous, so an actor's hops would make it async; switch to an actor if an
// update ever has to await. The keys go out through a PassthroughSubject, which fans each one out
// to every listener subscribed at the time.

/// A vendor's flag values, by key, and the keys whose values change, for a ``Vendor`` to answer
/// from and report through.
///
/// ```swift
/// final class RemoteConfigVendor: Vendor {
///     private let store = FlagValueStore()
///
///     var changes: AnyAsyncSequence<String> { store.changes }
///
///     func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
///         store[key]
///     }
///
///     func receive(_ values: [String: FlagValue]) {
///         store.replaceValues(with: values)
///     }
/// }
/// ```
///
/// Its values change in place, and every holder of the store sees the change, so it is a class.
/// When the store is released, ``changes`` ends for every listener.
public final class FlagValueStore: Sendable {
    private let storage: Mutex<[String: FlagValue]>
    private let changedKeys = PassthroughSubject<String>()

    /// The value of each flag, by key.
    ///
    /// - Complexity: O(1); the dictionary is copied on write.
    public var values: [String: FlagValue] {
        storage.withLock { $0 }
    }

    /// The key of each flag whose value is updated, removed or replaced, from when an iterator is
    /// made until the store is released.
    public var changes: AnyAsyncSequence<String> {
        changedKeys.eraseToAnyAsyncSequence()
    }

    /// A store holding `values`.
    ///
    /// - Parameter values: The value of each flag, by key.
    public init(_ values: [String: FlagValue] = [:]) {
        storage = Mutex(values)
    }

    // A released store's values never change again, so `changes` ends rather than leaving
    // listeners suspended until their tasks are cancelled. Values already sent still arrive first.
    deinit {
        changedKeys.send(completion: .finished)
    }

    /// The value for `key`, or `nil` when the store has none.
    ///
    /// - Complexity: O(1) on average.
    public subscript(key: String) -> FlagValue? {
        storage.withLock { $0[key] }
    }

    /// Holds `value` for `key` from now on, and reports `key` through ``changes``, even when the
    /// value is the one `key` already had.
    ///
    /// - Parameters:
    ///   - value: The flag's new value.
    ///   - key: The flag's key.
    /// - Returns: The value `key` had, or `nil` when it had none.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    @discardableResult
    public func updateValue(_ value: FlagValue, forKey key: String) -> FlagValue? {
        let previous = storage.withLock { $0.updateValue(value, forKey: key) }
        changedKeys.send(key)
        return previous
    }

    /// Holds no value for `key` from now on, and reports `key` through ``changes``, even when
    /// `key` had no value.
    ///
    /// - Parameter key: The flag's key.
    /// - Returns: The value `key` had, or `nil` when it had none.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    @discardableResult
    public func removeValue(forKey key: String) -> FlagValue? {
        let previous = storage.withLock { $0.removeValue(forKey: key) }
        changedKeys.send(key)
        return previous
    }

    /// Holds `newValues` from now on, and reports through ``changes`` each key whose value they
    /// add, change or remove, in sorted order.
    ///
    /// Values no different from the current ones report nothing.
    ///
    /// - Parameter newValues: The value of each flag, by key.
    /// - Returns: The keys reported, sorted.
    /// - Complexity: O(*k* log *k*), where *k* is the number of keys in either the current values
    ///   or `newValues`, plus one step per listener to ``changes`` for each changed key.
    @discardableResult
    public func replaceValues(with newValues: [String: FlagValue]) -> [String] {
        let changed = storage.withLock { values in
            let changed = values.keysDiffering(from: newValues)
            values = newValues
            return changed
        }
        for key in changed {
            changedKeys.send(key)
        }
        return changed
    }
}

extension [String: FlagValue] {
    /// The keys whose value differs between `self` and `other`, present in one and not the other
    /// included, sorted.
    fileprivate func keysDiffering(from other: Self) -> [String] {
        let differing = Set(keys).union(other.keys).filter { self[$0] != other[$0] }
        return differing.sorted()
    }
}
