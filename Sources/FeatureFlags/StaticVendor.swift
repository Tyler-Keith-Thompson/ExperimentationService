// A class rather than a struct, for the same reason as the FlagValueStore it wraps: its values
// change in place, and every holder sees the change. The store holds the values and reports the
// keys; this type adds the vendor's name and its answers.

/// A vendor that answers from a dictionary, whatever the context: for tests, previews, and apps
/// that ship their flags' values or set them at run time.
///
/// ```swift
/// let vendor = StaticVendor(["new-checkout": .bool(true)])
/// vendor.updateValue(.bool(false), forKey: "new-checkout")
/// ```
///
/// Its values change in place, and every holder of the vendor sees the change, so it is a class.
public final class StaticVendor: Vendor {
    private let store: FlagValueStore

    /// The value of each flag the vendor answers for, by key.
    ///
    /// - Complexity: O(1); the dictionary is copied on write.
    public var values: [String: FlagValue] {
        store.values
    }

    /// The name evaluations give as the source of the vendor's answers.
    public let name: String

    /// The key of each flag whose value is updated or removed, from when an iterator is made
    /// until the vendor is released.
    public var changes: AnyAsyncSequence<String> {
        store.changes
    }

    /// A vendor answering with `values`.
    ///
    /// - Parameters:
    ///   - values: The value of each flag, by key.
    ///   - name: The name evaluations give as the source of the vendor's answers, so that two
    ///     static vendors of one client can be told apart.
    public init(_ values: [String: FlagValue], name: String = "StaticVendor") {
        store = FlagValueStore(values)
        self.name = name
    }

    /// The value for `key`, or `nil` when ``values`` has none.
    ///
    /// - Complexity: O(1) on average.
    public func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        store[key]
    }

    /// Answers `value` for `key` from now on, and reports `key` through ``changes``.
    ///
    /// - Parameters:
    ///   - value: The flag's new value.
    ///   - key: The flag's key.
    /// - Returns: The value `key` had, or `nil` when it had none.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    @discardableResult
    public func updateValue(_ value: FlagValue, forKey key: String) -> FlagValue? {
        store.updateValue(value, forKey: key)
    }

    /// Answers `nil` for `key` from now on, so the flag has its default value, and reports `key`
    /// through ``changes``.
    ///
    /// - Parameter key: The flag's key.
    /// - Returns: The value `key` had, or `nil` when it had none.
    /// - Complexity: O(1) on average, plus one step per listener to ``changes``.
    @discardableResult
    public func removeValue(forKey key: String) -> FlagValue? {
        store.removeValue(forKey: key)
    }
}
