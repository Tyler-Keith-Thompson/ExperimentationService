#if canImport(UnleashProxyClientSwift)
import Afluent
import DependencyInjection
import Foundation
import UnleashProxyClientSwift

// @unchecked because the SDK's client is a class it never marks Sendable. It locks its context
// itself, and this type only reads the storage (behind a Mutex), calls `updateContext`, which
// locks and then fetches on a global queue, and calls `stop` once, in deinit.
final class _UnleashService: UnleashService, @unchecked Sendable {
    private let client: UnleashClientBase
    private let storage: ToggleStorage

    init(configuration: UnleashConfiguration) {
        let storage = ToggleStorage()
        // A poller of its own, as the client takes no storage provider but does take a poller.
        let poller = Poller(
            refreshInterval: configuration.refreshIntervalSeconds,
            unleashUrl: configuration.frontendURL,
            apiKey: configuration.clientKey,
            session: Container.unleashPollerSession(),
            storageProvider: storage,
            appName: configuration.appName,
            connectionId: UUID()
        )
        client = UnleashClientBase(
            unleashUrl: configuration.frontendURL.absoluteString,
            clientKey: configuration.clientKey,
            refreshInterval: configuration.refreshIntervalSeconds,
            appName: configuration.appName,
            environment: configuration.environment,
            poller: poller
        )
        self.storage = storage
    }

    // The poller's timer is a dispatch source, which keeps firing after its owner is released
    // until it is cancelled. The storage can outlive this service (a fetch in flight holds the
    // poller), so `changes` ends here, when the vendor holding the service is released, rather
    // than leaving listeners suspended until their tasks are cancelled.
    deinit {
        client.stop()
        // AFLU-90: completion racing a consumer whose task is being cancelled can deadlock in
        // Afluent's SubjectBroadcaster until the Afluent fix ships.
        storage.changes.send(completion: .finished)
    }

    var toggles: [String: Toggle] {
        storage.toggles
    }

    var changes: AnyAsyncSequence<String> {
        storage.changes.eraseToAnyAsyncSequence()
    }

    func updateContext(userId: String?, properties: [String: String]) -> any AsynchronousUnitOfWork<Void> {
        DeferredTask { [self] in
            // A SingleValueSubject rather than a continuation: cancelling the work ends the wait,
            // though not the SDK's fetch, and a late completion is dropped.
            let fetched = SingleValueSubject<Void>()
            client.updateContext(context: userId.map { ["userId": $0] } ?? [:], properties: properties) { error in
                if let error {
                    try? fetched.send(error: error)
                } else {
                    try? fetched.send()
                }
            }
            try await fetched.execute()
        }
    }
}

extension Container {
    /// The Unleash SDK client an ``UnleashVendor`` reads, one for each vendor, for a
    /// configuration.
    ///
    /// A vendor resolves it once, when it is made. A test that makes a vendor inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered. Register a
    /// mock:
    ///
    /// ```swift
    /// Container.unleashService.register { _ in service }
    /// ```
    ///
    /// or opt into the SDK's client with `Container.unleashService.useProduction()`, and register
    /// `Container.unleashPollerSession` to answer its requests.
    public static let unleashService = Factory { (configuration: UnleashConfiguration) in
        _UnleashService(configuration: configuration) as any UnleashService
    }
}
#endif
