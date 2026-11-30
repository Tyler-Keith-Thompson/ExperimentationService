import FeatureFlags

/// What the server answered for one flag.
enum Evaluation: Hashable, Sendable {
    /// The flag's value.
    case value(FlagValue)
    /// An error other than the flag not existing, such as `TYPE_MISMATCH`, `PARSE_ERROR` or
    /// `TARGETING_KEY_MISSING`.
    case failed
}
