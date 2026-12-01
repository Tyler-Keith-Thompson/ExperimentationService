#if canImport(Statsig)
extension StatsigConfiguration {
    /// Why a ``StatsigConfiguration`` can't be made from the arguments it was given.
    public enum InvalidArgument: Error, Hashable, Sendable {
        /// The SDK key is empty, or only whitespace.
        case emptySDKKey
        /// The SDK key is a server secret key (`secret-...`), which a client must never hold.
        case serverSecretKey
        /// The refresh interval is zero or less.
        case nonPositiveRefreshInterval
    }
}
#endif
