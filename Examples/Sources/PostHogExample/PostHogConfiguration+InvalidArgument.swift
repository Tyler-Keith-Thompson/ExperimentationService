#if canImport(PostHog)
extension PostHogConfiguration {
    /// Why a ``PostHogConfiguration`` can't be made from the arguments it was given.
    public enum InvalidArgument: Error, Hashable, Sendable {
        /// The project token is empty, or only whitespace.
        case emptyProjectToken
        /// The project token is a personal API key (`phx_...`), which PostHog's client endpoints
        /// refuse.
        case personalAPIKey
        /// The host has no scheme, such as `us.i.posthog.com`.
        case missingURLScheme
    }
}
#endif
