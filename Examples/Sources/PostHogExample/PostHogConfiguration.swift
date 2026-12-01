#if canImport(PostHog)
import Foundation
import PostHog

/// Which PostHog project a ``PostHogVendor`` reads flags from, and where PostHog is.
public struct PostHogConfiguration: Hashable, Sendable {
    /// The project's token (`phc_...`), which PostHog's client endpoints check.
    public let projectToken: String
    /// PostHog's address, such as `https://us.i.posthog.com`, or a reverse proxy's.
    public let host: URL

    /// A configuration for the project whose token is `projectToken`, at `host`.
    ///
    /// - Parameters:
    ///   - projectToken: The project's token, with no surrounding whitespace.
    ///   - host: PostHog's address: `https://us.i.posthog.com`, `https://eu.i.posthog.com`, or a
    ///     reverse proxy's.
    /// - Throws: ``InvalidArgument/emptyProjectToken`` when `projectToken` is empty or only
    ///   whitespace, ``InvalidArgument/personalAPIKey`` when it is a personal API key (`phx_...`),
    ///   and ``InvalidArgument/missingURLScheme`` when `host` has no scheme, such as
    ///   `us.i.posthog.com`.
    public init(projectToken: String, host: URL) throws(InvalidArgument) {
        // The SDK disables itself, with a log line and nothing else, for an empty token or a
        // personal API key, so every load would fail; this throws instead.
        guard !projectToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .emptyProjectToken
        }
        guard !projectToken.hasPrefix("phx_") else {
            throw .personalAPIKey
        }
        // The SDK takes a host it can't read as PostHog's US cloud, which would send this project's
        // requests somewhere other than where the caller said.
        guard host.scheme != nil else {
            throw .missingURLScheme
        }
        self.projectToken = projectToken
        self.host = host
    }

    /// The SDK's configuration: flags loaded when the vendor starts, and nothing captured on the
    /// SDK's own initiative, as the vendor's instance is there for flags.
    var postHogConfig: PostHogConfig {
        let config = PostHogConfig(projectToken: projectToken, host: host.absoluteString)
        // start(for:) loads the flags for its context; a preload would race it with the previous
        // launch's identity.
        config.preloadFeatureFlags = false
        // The SDK installs each of these integrations into one instance per process, the first set
        // up. Left on, the vendor's instance could take them from the app's own.
        config.captureApplicationLifecycleEvents = false
        config.captureScreenViews = false
        config.enableSwizzling = false
        #if os(iOS) || os(macOS)
            config.capturePushNotificationSubscriptions = false
            config.capturePushNotificationOpened = false
        #endif
        let session = URLSessionConfiguration.default
        session.protocolClasses = [FlagsURLProtocol.self] + (session.protocolClasses ?? [])
        config.urlSessionConfiguration = session
        return config
    }
}
#endif
