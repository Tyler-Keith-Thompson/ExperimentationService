/// Who and what a flag is evaluated for: the subject's targeting key, and attributes a vendor's
/// rules can match on.
public struct EvaluationContext: Hashable, Sendable {
    /// The subject a vendor targets and buckets by, such as a user's identifier, or `nil` for an
    /// anonymous one.
    public var targetingKey: String?
    /// Facts about the subject, by name, such as `"country"` or `"plan"`.
    public var attributes: [String: FlagValue]

    /// A context for the subject `targetingKey`.
    ///
    /// - Parameters:
    ///   - targetingKey: The subject's identifier, or `nil` for an anonymous one.
    ///   - attributes: Facts about the subject, by name.
    public init(targetingKey: String? = nil, attributes: [String: FlagValue] = [:]) {
        self.targetingKey = targetingKey
        self.attributes = attributes
    }
}
