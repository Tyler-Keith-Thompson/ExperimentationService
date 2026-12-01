#if canImport(ConfigCat)
extension ConfigCatVendor {
    /// Why a load got no config from ConfigCat's CDN.
    public enum Failure: Error, Hashable, Sendable {
        /// ConfigCat knows no config by the SDK key (403 or 404).
        case invalidSDKKey
        /// ConfigCat asked for fewer requests (429).
        case rateLimited
        /// ConfigCat failed to serve the config (a 5xx status).
        case serverError
        /// ConfigCat answered with a status the config download doesn't give.
        case unexpectedStatus
        /// ConfigCat answered with a success the SDK couldn't read as a config.
        case malformedResponse
        /// No response came within the session's request timeout.
        case timedOut
        /// No response came back, such as when the network is down.
        case unreachable
        /// The SDK already holds a client for the SDK key that the vendor didn't make, such as
        /// another vendor's that hasn't been released. The SDK keeps one client per key, so the
        /// vendor makes its own at a later load, once that one is released.
        case sdkKeyInUse
    }
}
#endif
