#if canImport(ConfigCat)
import ConfigCat
import Foundation

/// Which ConfigCat config a ``ConfigCatVendor`` reads, and how often it refreshes.
public struct ConfigCatConfiguration: Hashable, Sendable {
    /// The config's SDK key (`configcat-sdk-1/...`), as the ConfigCat dashboard shows it.
    public let sdkKey: String
    /// How old the config may get before ``ConfigCatVendor/run()`` downloads it again.
    public let refreshInterval: Duration

    /// A configuration for the config whose SDK key is `sdkKey`.
    ///
    /// - Parameters:
    ///   - sdkKey: The config's SDK key: `configcat-sdk-1/` and two parts of 22 characters each,
    ///     or, for an older config, the two parts alone, separated by a slash.
    ///   - refreshInterval: How old the config may get before ``ConfigCatVendor/run()`` downloads
    ///     it again.
    /// - Throws: ``InvalidArgument/malformedSDKKey`` when `sdkKey` has neither shape, and
    ///   ``InvalidArgument/nonPositiveRefreshInterval`` when `refreshInterval` is zero or less.
    public init(sdkKey: String, refreshInterval: Duration = .seconds(60)) throws(InvalidArgument) {
        // The SDK asserts on a key of neither shape, which traps in a debug build; this throws
        // instead. The shapes are the SDK's own check (`Utils.validateSdkKey` in 11.3.2).
        guard sdkKey.isConfigCatSDKKey else {
            throw .malformedSDKKey
        }
        guard refreshInterval > .zero else {
            throw .nonPositiveRefreshInterval
        }
        self.sdkKey = sdkKey
        self.refreshInterval = refreshInterval
    }

    /// The SDK's options: requests through a session made from `sessionConfiguration`, polling
    /// left to the vendor, and no cache beyond the client's memory.
    func configCatOptions(sessionConfiguration: URLSessionConfiguration) -> ConfigCatOptions {
        let options = ConfigCatOptions()
        // The SDK's auto polling runs on a DispatchSourceTimer no test can advance, so the vendor
        // downloads when its own clock says to, through forceRefresh.
        options.pollingMode = PollingModes.manualPoll()
        options.sessionConfiguration = sessionConfiguration
        // The default cache writes the config to UserDefaults under the SDK key, which would
        // outlive the vendor and answer for a later one before its first download; an app that
        // wants the config across launches can give the SDK a ConfigCache of its own here.
        options.configCache = nil
        return options
    }
}

extension String {
    /// Whether the text has the shape of a ConfigCat SDK key.
    fileprivate var isConfigCatSDKKey: Bool {
        let parts = split(separator: "/", omittingEmptySubsequences: false)
        switch parts.count {
        case 2: return parts.allSatisfy { $0.count == 22 }
        case 3: return parts[0] == "configcat-sdk-1" && parts.dropFirst().allSatisfy { $0.count == 22 }
        default: return false
        }
    }
}
#endif
