#if canImport(Split)
import Foundation
import Split

/// Which Split environment a ``SplitVendor`` reads, how often it refreshes, and where the SDK
/// keeps its cache.
public struct SplitConfiguration: Hashable, Sendable {
    /// The environment's client-side SDK key.
    public let sdkKey: String
    /// How old the definitions may get before ``SplitVendor/run()`` loads them again.
    public let refreshInterval: Duration
    /// How long a load waits for the SDK to be ready before it fails with
    /// ``SplitVendor/Failure/timedOut``.
    public let readyTimeout: Duration
    /// What the SDK's cache file name starts with, or `nil` for the SDK's default name.
    public let cachePrefix: String?

    /// A configuration for the environment whose client-side SDK key is `sdkKey`.
    ///
    /// - Parameters:
    ///   - sdkKey: The environment's client-side SDK key.
    ///   - refreshInterval: How old the definitions may get before ``SplitVendor/run()`` loads
    ///     them again.
    ///   - readyTimeout: How long a load waits for the SDK to be ready, on `Container.splitClock`.
    ///   - cachePrefix: What the SDK's cache file name starts with: ASCII letters and digits, or
    ///     `nil` for the SDK's default name. Two configurations with one SDK key and one prefix
    ///     share a cache.
    /// - Throws: ``InvalidArgument/emptySDKKey`` when `sdkKey` is empty or only whitespace,
    ///   ``InvalidArgument/nonPositiveRefreshInterval`` or
    ///   ``InvalidArgument/nonPositiveReadyTimeout`` when that duration is zero or less, and
    ///   ``InvalidArgument/invalidCachePrefix`` when `cachePrefix` holds anything else.
    public init(
        sdkKey: String,
        refreshInterval: Duration = .seconds(60),
        readyTimeout: Duration = .seconds(10),
        cachePrefix: String? = nil
    ) throws(InvalidArgument) {
        // The SDK's factory builder refuses an empty key by returning no factory at all; this
        // throws instead.
        guard !sdkKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .emptySDKKey
        }
        guard refreshInterval > .zero else {
            throw .nonPositiveRefreshInterval
        }
        guard readyTimeout > .zero else {
            throw .nonPositiveReadyTimeout
        }
        // The SDK puts the prefix in a file name as it is.
        if let cachePrefix, cachePrefix.isEmpty || !cachePrefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            throw .invalidCachePrefix
        }
        self.sdkKey = sdkKey
        self.refreshInterval = refreshInterval
        self.readyTimeout = readyTimeout
        self.cachePrefix = cachePrefix
    }

    /// The SDK's configuration: every request to `endpoints`, one sync when a client is made and
    /// none after, and no ready timeout of its own.
    func splitClientConfig(endpoints: ServiceEndpoints) -> SplitClientConfig {
        let config = SplitClientConfig()
        config.serviceEndpoints = endpoints
        // The SDK polls and streams on timers no test can advance, and offers no call to sync
        // now, so it syncs once, when a load makes its client, and the vendor loads on its own
        // clock. Streaming would need the proxy to relay server-sent events as they come.
        config.syncEnabled = false
        config.streamingEnabled = false
        // The load times out on the vendor's clock instead, which a test can advance.
        config.sdkReadyTimeOut = -1
        config.prefix = cachePrefix
        return config
    }
}
#endif
