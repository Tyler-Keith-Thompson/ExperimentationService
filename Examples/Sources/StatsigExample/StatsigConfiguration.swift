#if canImport(Statsig)
import Foundation
import Statsig

/// Which Statsig project a ``StatsigVendor`` reads from, and how often it refreshes.
public struct StatsigConfiguration: Hashable, Sendable {
    /// The project's client SDK key (`client-...`).
    public let sdkKey: String
    /// How old the values may get before ``StatsigVendor/run()`` refreshes them.
    public let refreshInterval: Duration

    /// A configuration for the project whose client SDK key is `sdkKey`.
    ///
    /// - Parameters:
    ///   - sdkKey: The project's client SDK key, with no surrounding whitespace.
    ///   - refreshInterval: How old the values may get before ``StatsigVendor/run()`` refreshes
    ///     them.
    /// - Throws: ``InvalidArgument/emptySDKKey`` when `sdkKey` is empty or only whitespace,
    ///   ``InvalidArgument/serverSecretKey`` when it is a server secret key (`secret-...`), and
    ///   ``InvalidArgument/nonPositiveRefreshInterval`` when `refreshInterval` is zero or less.
    public init(sdkKey: String, refreshInterval: Duration = .seconds(60)) throws(InvalidArgument) {
        // The SDK's static `Statsig.initialize` refuses both keys, but a StatsigClient made
        // directly takes them and fails every request; this throws instead.
        guard !sdkKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .emptySDKKey
        }
        guard !sdkKey.hasPrefix("secret-") else {
            throw .serverSecretKey
        }
        guard refreshInterval > .zero else {
            throw .nonPositiveRefreshInterval
        }
        self.sdkKey = sdkKey
        self.refreshInterval = refreshInterval
    }

    /// The SDK's options: requests through `session`, no load until the vendor starts, and no
    /// events beyond exposures.
    func statsigOptions(session: URLSession) -> StatsigOptions {
        StatsigOptions(
            // The vendor's exposures don't need the app's view controller in them.
            disableCurrentVCLogging: true,
            // start(for:) loads the values for its context; a load at setup would race it with an
            // anonymous user's.
            initializeOffline: true,
            disableDiagnostics: true,
            urlSession: session
        )
    }
}
#endif
