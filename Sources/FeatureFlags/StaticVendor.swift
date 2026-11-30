/// A vendor that answers from a dictionary, whatever the context: for tests, previews, and apps
/// that ship their flags' values.
///
/// ```swift
/// let vendor = StaticVendor(["new-checkout": .bool(true)])
/// ```
public struct StaticVendor: Vendor, Hashable {
    /// The value of each flag the vendor answers for, by key.
    public let values: [String: FlagValue]

    /// A vendor answering with `values`.
    ///
    /// - Parameter values: The value of each flag, by key.
    public init(_ values: [String: FlagValue]) {
        self.values = values
    }

    /// The value for `key`, or `nil` when ``values`` has none.
    ///
    /// - Complexity: O(1) on average.
    public func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        values[key]
    }
}
