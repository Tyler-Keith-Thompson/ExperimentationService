#if canImport(Split)
extension SplitConfiguration {
    /// Why a ``SplitConfiguration`` can't be made from the arguments it was given.
    public enum InvalidArgument: Error, Hashable, Sendable {
        /// The SDK key is empty or only whitespace.
        case emptySDKKey
        /// The refresh interval is zero or less.
        case nonPositiveRefreshInterval
        /// The ready timeout is zero or less.
        case nonPositiveReadyTimeout
        /// The cache prefix holds something other than ASCII letters and digits.
        case invalidCachePrefix
    }
}
#endif
