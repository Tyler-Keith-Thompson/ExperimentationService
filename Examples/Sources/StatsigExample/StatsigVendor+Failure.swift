#if canImport(Statsig)
extension StatsigVendor {
    /// Why a load got no values from Statsig's `/v1/initialize` endpoint.
    public enum Failure: Error, Hashable, Sendable {
        /// The context's targeting key is blank.
        case invalidContext
        /// Statsig refused the SDK key (401 or 403).
        case unauthorized
        /// Statsig asked for fewer requests (429).
        case rateLimited
        /// Statsig failed to evaluate the values (a 5xx status, after the SDK's retries).
        case serverError
        /// Statsig answered with a status `/v1/initialize` doesn't give, such as 404 for an
        /// address that isn't Statsig's.
        case unexpectedStatus
        /// Statsig answered with a success the SDK couldn't read as JSON.
        case malformedResponse
        /// No response came within the SDK's initialization timeout.
        case timedOut
        /// No response came back, such as when the network is down.
        case unreachable
    }
}
#endif
