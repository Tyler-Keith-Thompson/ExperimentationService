#if canImport(LaunchDarkly)
extension LaunchDarklyConfiguration {
    /// Why a ``LaunchDarklyConfiguration`` can't be made from the arguments it was given.
    public enum InvalidArgument: Error, Hashable, Sendable {
        /// The mobile key is empty.
        case emptyMobileKey
        /// The start wait time is zero or less.
        case nonPositiveStartWait
    }
}
#endif
