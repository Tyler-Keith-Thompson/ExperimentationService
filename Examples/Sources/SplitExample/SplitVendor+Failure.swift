#if canImport(Split)
extension SplitVendor {
    /// Why a load got no feature flag definitions from Split.
    public enum Failure: Error, Hashable, Sendable {
        /// The context has no targeting key, a blank one, one longer than Split's 250 characters,
        /// or a `bucketingKey` attribute that isn't text of that kind.
        case invalidContext
        /// The SDK couldn't make a client, as when it can't open its cache on disk.
        case sdkUnavailable
        /// Split refused the SDK key (401 or 403).
        case unauthorized
        /// Split asked for fewer requests (429).
        case rateLimited
        /// Split failed to serve the definitions (a 5xx status).
        case serverError
        /// Split answered with a status its definitions endpoints don't give.
        case unexpectedStatus
        /// Split answered with a success whose body isn't a JSON object.
        case malformedResponse
        /// The SDK wasn't ready within the configuration's `readyTimeout`.
        case timedOut
        /// No response came back, such as when the network is down.
        case unreachable
    }
}
#endif
