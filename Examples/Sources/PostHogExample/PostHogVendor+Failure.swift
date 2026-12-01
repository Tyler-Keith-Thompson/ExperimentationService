#if canImport(PostHog)
extension PostHogVendor {
    /// Why a start got no flags from PostHog's `/flags` endpoint.
    public enum Failure: Error, Hashable, Sendable {
        /// PostHog refused the context (400), or its targeting key is blank.
        case invalidContext
        /// PostHog refused the project token (401 or 403).
        case unauthorized
        /// PostHog asked for fewer requests (429).
        case rateLimited
        /// PostHog failed to evaluate the flags (a 5xx status).
        case serverError
        /// PostHog answered with a status `/flags` doesn't give, such as 404 for a host that isn't
        /// PostHog's.
        case unexpectedStatus
        /// PostHog answered with a success the SDK couldn't read as flags: not JSON, or neither
        /// `flags` nor `featureFlags` in it.
        case malformedResponse
        /// No response came back, such as when the host can't be reached.
        case unreachable
    }
}
#endif
