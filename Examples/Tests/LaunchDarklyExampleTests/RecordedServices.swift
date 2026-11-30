// The SDK's own seams, for the tests that run its real client. LaunchDarkly builds its network
// service, stream, caches and reachability check behind ClientServiceCreating, an internal factory
// its own tests swap through an internal `LDClient.start(serviceFactory:...)`. Nothing public
// reaches it: the SDK fetches over a private static URLSession and streams through an EventSource
// it makes itself. So these tests `@testable import LaunchDarkly`, which SwiftPM's debug test
// builds allow for every module, and hand that start a factory of their own.
//
// The protocols below restate the SDK's internal ones so Mockable generates their doubles: Mockable
// mocks a protocol it's attached to, and can't be attached to the SDK's. RecordedServices is the
// SDK's own ClientServiceFactory with those seams put in: it isn't a double itself, as everything
// else it makes is the SDK's real flag store, synchronizer, change notifier and event reporter.

#if canImport(LaunchDarkly)
import Foundation
@testable import LaunchDarkly
import LDSwiftEventSource
import Mockable

/// The SDK's `DarklyServiceProvider`: LaunchDarkly's servers, for polls, streams and events.
@Mockable
protocol LaunchDarklyNetwork: DarklyServiceProvider {
    var config: LDConfig { get }
    var context: LDContext { get set }
    var diagnosticCache: DiagnosticCaching? { get }

    func getFeatureFlags(useReport: Bool, completion: ServiceCompletionHandler?)
    func resetFlagResponseCache(etag: String?)
    func createEventSource(useReport: Bool, handler: EventHandler, errorHandler: ConnectionErrorHandler?) -> DarklyStreamingProvider
    func publishEventData(_ eventData: Data, _ payloadId: String, completion: ServiceCompletionHandler?)
    func publishDiagnostic<T: DiagnosticEvent & Encodable>(diagnosticEvent: T, completion: ServiceCompletionHandler?)
}

/// The SDK's `DarklyStreamingProvider`: one streaming connection.
@Mockable
protocol LaunchDarklyStream: DarklyStreamingProvider {
    func start()
    func stop()
}

/// The SDK's `KeyedValueCaching`, which it backs with `UserDefaults` to keep flags across launches.
@Mockable
protocol LaunchDarklyKeyedValueCache: KeyedValueCaching {
    func set(_ value: Data, forKey: String)
    func data(forKey: String) -> Data?
    func dictionary(forKey: String) -> [String: Any]?
    func removeObject(forKey: String)
    func removeAll()
    func keys() -> [String]
}

/// The SDK's `NetworkReporting`, which asks the machine whether it has a route to the network.
@Mockable
protocol LaunchDarklyNetworkReporter: NetworkReporting {
    func isConnectedToNetwork() -> Bool
}

/// The SDK's `CacheConverting`, which migrates caches older SDKs left in `UserDefaults`.
@Mockable
protocol LaunchDarklyCacheConverter: CacheConverting {
    func convertCacheData(serviceFactory: ClientServiceCreating, keysToConvert: [MobileKey], maxCachedContexts: Int)
}

/// The SDK's own service factory, with LaunchDarkly's servers, the on-disk caches and the
/// reachability check replaced by `network`, `cache`, `reachability` and `cacheConverter`.
final class RecordedServices: ClientServiceCreating {
    private let sdk = ClientServiceFactory(logger: .disabled)
    private let network: any LaunchDarklyNetwork
    private let cache: any LaunchDarklyKeyedValueCache
    private let reachability: any LaunchDarklyNetworkReporter
    private let cacheConverter: any LaunchDarklyCacheConverter

    init(
        network: any LaunchDarklyNetwork,
        cache: any LaunchDarklyKeyedValueCache,
        reachability: any LaunchDarklyNetworkReporter,
        cacheConverter: any LaunchDarklyCacheConverter
    ) {
        self.network = network
        self.cache = cache
        self.reachability = reachability
        self.cacheConverter = cacheConverter
    }

    func makeKeyedValueCache(cacheKey: String?) -> KeyedValueCaching { cache }
    func makeCacheConverter() -> CacheConverting { cacheConverter }
    func makeNetworkReporter() -> NetworkReporting { reachability }

    func makeDarklyServiceProvider(config: LDConfig, context: LDContext, envReporter: EnvironmentReporting) -> DarklyServiceProvider {
        network.context = context
        return network
    }

    // The SDK's factory makes the flag cache over its own keyed caches, so this one makes it over
    // `cache`.
    func makeFeatureFlagCache(mobileKey: String, maxCachedContexts: Int) -> FeatureFlagCaching {
        FeatureFlagCache(serviceFactory: self, mobileKey: mobileKey, maxCachedContexts: maxCachedContexts)
    }

    // Everything below is the SDK's own.
    func makeFlagSynchronizer(
        streamingMode: LDStreamingMode,
        pollingInterval: TimeInterval,
        useReport: Bool,
        lastUpdated: Date?,
        service: DarklyServiceProvider
    ) -> LDFlagSynchronizing {
        sdk.makeFlagSynchronizer(
            streamingMode: streamingMode,
            pollingInterval: pollingInterval,
            useReport: useReport,
            lastUpdated: lastUpdated,
            service: service
        )
    }

    // swiftlint:disable:next function_parameter_count
    func makeFlagSynchronizer(
        streamingMode: LDStreamingMode,
        pollingInterval: TimeInterval,
        useReport: Bool,
        lastUpdated: Date?,
        service: DarklyServiceProvider,
        onSyncComplete: FlagSyncCompleteClosure?
    ) -> LDFlagSynchronizing {
        sdk.makeFlagSynchronizer(
            streamingMode: streamingMode,
            pollingInterval: pollingInterval,
            useReport: useReport,
            lastUpdated: lastUpdated,
            service: service,
            onSyncComplete: onSyncComplete
        )
    }

    func makeFlagChangeNotifier() -> FlagChangeNotifying { sdk.makeFlagChangeNotifier() }

    func makeEventReporter(config: LDConfig, service: DarklyServiceProvider) -> EventReporting {
        sdk.makeEventReporter(config: config, service: service)
    }

    func makeEventReporter(config: LDConfig, service: DarklyServiceProvider, onSyncComplete: EventSyncCompleteClosure?) -> EventReporting {
        sdk.makeEventReporter(config: config, service: service, onSyncComplete: onSyncComplete)
    }

    // swiftlint:disable:next function_parameter_count
    func makeStreamingProvider(
        url: URL,
        httpHeaders: [String: String],
        connectMethod: String,
        connectBody: Data?,
        handler: EventHandler,
        delegate: RequestHeaderTransform?,
        errorHandler: ConnectionErrorHandler?
    ) -> DarklyStreamingProvider {
        sdk.makeStreamingProvider(
            url: url,
            httpHeaders: httpHeaders,
            connectMethod: connectMethod,
            connectBody: connectBody,
            handler: handler,
            delegate: delegate,
            errorHandler: errorHandler
        )
    }

    func makeEnvironmentReporter(config: LDConfig) -> EnvironmentReporting { sdk.makeEnvironmentReporter(config: config) }
    func makeThrottler(environmentReporter: EnvironmentReporting) -> Throttling { sdk.makeThrottler(environmentReporter: environmentReporter) }
    func makeConnectionInformation() -> ConnectionInformation { sdk.makeConnectionInformation() }
    func makeDiagnosticCache(sdkKey: String) -> DiagnosticCaching { sdk.makeDiagnosticCache(sdkKey: sdkKey) }

    func makeDiagnosticReporter(config: LDConfig, service: DarklyServiceProvider, environmentReporter: EnvironmentReporting) -> DiagnosticReporting {
        sdk.makeDiagnosticReporter(config: config, service: service, environmentReporter: environmentReporter)
    }

    func makeFlagStore() -> FlagMaintaining { sdk.makeFlagStore() }
}

// @unchecked because the SDK's handler types aren't Sendable; its FlagSynchronizer, the handler,
// takes events from any thread, as its real stream calls it from the stream's own queue.
/// What the SDK hands a stream it creates: where its events go, and the callback a dropped
/// connection reports to.
struct StreamConnection: @unchecked Sendable {
    let handler: EventHandler
    let errorHandler: ConnectionErrorHandler?
}
#endif
