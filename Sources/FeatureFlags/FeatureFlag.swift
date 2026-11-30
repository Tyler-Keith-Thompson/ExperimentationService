/// A feature flag: the key a vendor knows it by and the value it has when no vendor answers.
///
/// ```swift
/// let newCheckout = FeatureFlag("new-checkout", default: false)
/// ```
public struct FeatureFlag<Value: FlagValueConvertible>: Sendable {
    /// The key a vendor resolves.
    public let key: String
    /// The value the flag has when the vendor has no answer, or fails.
    public let defaultValue: Value

    /// A flag a vendor knows as `key`.
    ///
    /// - Parameters:
    ///   - key: The key a vendor resolves.
    ///   - defaultValue: The value when the vendor has no answer, or fails.
    public init(_ key: String, default defaultValue: Value) {
        self.key = key
        self.defaultValue = defaultValue
    }
}

extension FeatureFlag: Equatable where Value: Equatable {}
extension FeatureFlag: Hashable where Value: Hashable {}
