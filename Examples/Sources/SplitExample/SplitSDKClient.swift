#if canImport(Split)
import FeatureFlags
import Foundation
import Split

// One SDK factory per load: the SDK offers no call to sync now, and its polling runs on timers no
// test can advance, so each load makes a factory, which syncs once as it starts, and the service
// keeps the one whose sync last succeeded. The SDK's cache, shared by factories with one SDK key
// and cache prefix, keeps that cheap: a new factory asks only for the changes since the definitions
// it read from the cache.
//
// @unchecked because the SDK's factory, client and attributes aren't Sendable. The SDK guards its
// own state with locks and queues (read in 3.8.2's source); this type sets its handler and reads
// its attributes only in init, and destroys its client once.

/// An SDK factory a load made for one subject, its client, and the route its requests take.
final class SplitSDKClient: @unchecked Sendable {
    /// Who the client evaluates for.
    let subject: SplitSubject
    /// The route the client's requests take.
    let route: SplitRoute
    private let factory: SplitFactory
    private let client: SplitClient
    private let attributes: [String: Any]

    /// A factory and client for `subject`, whose requests go to `endpoints`, which reports to
    /// `route` when it's ready.
    ///
    /// Its sync starts at once, and its requests wait for `route` to open.
    ///
    /// - Returns: `nil` when the SDK can't make a factory, as when it can't open its cache.
    init?(configuration: SplitConfiguration, subject: SplitSubject, endpoints: ServiceEndpoints, route: SplitRoute) {
        let builder = DefaultSplitFactoryBuilder()
        builder.setApiKey(configuration.sdkKey)
        builder.setKey(subject.key)
        builder.setConfig(configuration.splitClientConfig(endpoints: endpoints))
        guard let factory = builder.build() else {
            return nil
        }
        self.factory = factory
        client = factory.client
        self.subject = subject
        self.route = route
        attributes = subject.splitAttributes
        // The SDK drops a handler for an event that has already fired, so the route holds the
        // client's requests, on which readiness waits, until this is in place.
        client.on(event: .sdkReady, runInBackground: true) { [route] in
            route.ready()
        }
        route.open()
    }

    /// The SDK's answer for `key`: a feature flag's treatment as text, or for `name.config`, the
    /// configuration the treatment of the feature flag `name` carries, read from its JSON; `nil`
    /// for the SDK's `control` treatment, which it gives a feature flag it doesn't hold, or for a
    /// treatment with no configuration.
    ///
    /// The SDK records an impression for the feature flag.
    func flagValue(forKey key: String) -> FlagValue? {
        // Split's feature flag names hold no dot, so a name with this suffix is no flag of its own.
        let configurationSuffix = ".config"
        let readsConfiguration = key.hasSuffix(configurationSuffix) && key.count > configurationSuffix.count
        let name = readsConfiguration ? String(key.dropLast(configurationSuffix.count)) : key
        let result = client.getTreatmentWithConfig(name, attributes: attributes)
        guard result.treatment != "control" else {
            return nil
        }
        guard readsConfiguration else {
            return .string(result.treatment)
        }
        guard let configuration = result.config,
              let value = try? JSONDecoder().decode(FlagValue.self, from: Data(configuration.utf8)),
              value != .null
        else {
            return nil
        }
        return value
    }

    /// Destroys the client, which ends its factory, and calls `completion` once it has.
    ///
    /// The SDK queues a flush of the client's impressions and events, and calls `completion`
    /// before it's sent. The flush holds the SDK's state weakly, so it goes out only while this
    /// client is held, and reaches Split only while its route is registered.
    func destroy(then completion: @escaping @Sendable () -> Void) {
        // The SDK's destroy holds the client weakly and drops the completion once the client is
        // gone, so the completion holds this, and so the factory and client, until it runs.
        client.destroy { [self] in
            withExtendedLifetime(self) {
                completion()
            }
        }
    }
}
#endif
