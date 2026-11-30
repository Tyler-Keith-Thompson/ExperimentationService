#if canImport(UnleashProxyClientSwift)
import Foundation

/// Where an ``UnleashVendor`` reaches Unleash's Frontend API, and how often it polls.
public struct UnleashConfiguration: Hashable, Sendable {
    /// The Frontend API's address, such as `https://unleash.example.com/api/frontend`.
    public let frontendURL: URL
    /// The frontend token the API checks, sent as `Authorization`.
    public let clientKey: String
    /// The application's name, which Unleash puts in the context and its metrics.
    public let appName: String
    /// The environment Unleash puts in the context.
    public let environment: String
    /// How long from one fetch of the toggles to the next, in whole seconds; zero or less fetches
    /// once and never polls.
    public let refreshInterval: Duration

    /// A configuration for the Frontend API at `frontendURL`.
    ///
    /// - Parameters:
    ///   - frontendURL: The Frontend API's address.
    ///   - clientKey: The frontend token the API checks.
    ///   - appName: The application's name.
    ///   - environment: The environment Unleash puts in the context.
    ///   - refreshInterval: How long from one fetch to the next; fractions of a second are
    ///     dropped, and zero or less fetches once.
    /// - Throws: ``MissingURLScheme`` when `frontendURL` has no scheme, such as `unleash.example.com`.
    public init(
        frontendURL: URL,
        clientKey: String,
        appName: String = "unleash-swift-client",
        environment: String = "default",
        refreshInterval: Duration = .seconds(15)
    ) throws(MissingURLScheme) {
        // The SDK traps on an address with no scheme; this throws instead.
        guard frontendURL.scheme != nil else {
            throw MissingURLScheme()
        }
        self.frontendURL = frontendURL
        self.clientKey = clientKey
        self.appName = appName
        self.environment = environment
        self.refreshInterval = refreshInterval
    }

    /// The refresh interval as the SDK takes it: whole seconds, zero for no polling.
    var refreshIntervalSeconds: Int {
        Int(max(refreshInterval.components.seconds, 0))
    }
}

/// The error an ``UnleashConfiguration`` throws for a Frontend API address with no scheme.
public struct MissingURLScheme: Error, Hashable, Sendable {
    public init() {}
}
#endif
