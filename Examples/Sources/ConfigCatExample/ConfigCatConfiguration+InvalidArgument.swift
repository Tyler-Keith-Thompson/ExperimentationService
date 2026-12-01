#if canImport(ConfigCat)
extension ConfigCatConfiguration {
    /// Why a ``ConfigCatConfiguration`` can't be made from the arguments it was given.
    public enum InvalidArgument: Error, Hashable, Sendable {
        /// The SDK key has neither of the shapes ConfigCat gives SDK keys.
        case malformedSDKKey
        /// The refresh interval is zero or less.
        case nonPositiveRefreshInterval
    }
}
#endif
