import Afluent
import Mockable

/// Local values that take the place of the vendor's, by flag key: for debug tools, QA and tests
/// that force a flag's value.
///
/// A ``FlagClient`` asks its store before its vendor, and a flag with an override has that value
/// for reason ``FlagEvaluation/Reason/override``. The store holds raw ``FlagValue``s, as it can't
/// know a flag's type; ``FlagClient/setOverride(_:for:)`` checks the type before storing.
/// ``InMemoryOverrideStore`` keeps its overrides for the life of the process; conform a type of
/// your own to keep them across launches.
@Mockable
public protocol OverrideStore: Sendable {
    /// The keys of flags whose override was updated or removed, each as it changes.
    ///
    /// An iterator hears the changes made from its creation on. The sequence ends when the
    /// store's overrides stop changing.
    var changes: AnyAsyncSequence<String> { get }

    /// The override for the flag `key`, or `nil` when it has none.
    ///
    /// - Parameter key: The flag's key.
    /// - Returns: The override, or `nil` when the flag has none.
    func value(forKey key: String) -> FlagValue?

    /// Overrides the flag `key` with `value` from now on, and reports `key` through ``changes``.
    ///
    /// - Parameters:
    ///   - value: The flag's override.
    ///   - key: The flag's key.
    func updateValue(_ value: FlagValue, forKey key: String)

    /// Removes the override for the flag `key`, and reports `key` through ``changes``.
    ///
    /// - Parameter key: The flag's key.
    func removeValue(forKey key: String)

    /// Removes every override, and reports each key it removed through ``changes``.
    func removeAll()
}
