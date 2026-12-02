#if canImport(UnleashProxyClientSwift)
import Afluent
import DependencyInjection
import Foundation
import Synchronization
import UnleashProxyClientSwift

// @unchecked because the SDK's client is a class it never marks Sendable. It locks its context
// itself, and this type only reads the storage (behind a Mutex), calls `updateContext`, which
// locks and then fetches on a global queue, and calls `stop` once, in deinit.
//
// The client is made by the first `updateContext`, from the configuration that call is handed:
// the service is one per vendor, and its vendor hands it the same configuration every time.
final class _UnleashService: UnleashService, @unchecked Sendable {
    @ConstructorInjected(Container.unleashPollerSession) private var session: any PollerSession
    // Behind a Mutex, as two updates may run at once and only one of them may make the client.
    private let client = Mutex<MadeClient?>(nil)
    private let storage = ToggleStorage()

    // The poller's timer is a dispatch source, which keeps firing after its owner is released
    // until it is cancelled. The storage can outlive this service (a fetch in flight holds the
    // poller), so `changes` ends here, when the vendor holding the service is released, rather
    // than leaving listeners suspended until their tasks are cancelled.
    deinit {
        client.withLock { $0 }?.client.stop()
        storage.changes.send(completion: .finished)
    }

    var toggles: [String: Toggle] {
        storage.toggles
    }

    var changes: AnyAsyncSequence<String> {
        storage.changes.eraseToAnyAsyncSequence()
    }

    func updateContext(
        userId: String?,
        properties: [String: String],
        configuration: UnleashConfiguration
    ) -> any AsynchronousUnitOfWork<Void> {
        DeferredTask { [self] in
            let client = client(for: configuration).client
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

    /// The SDK client this service made, made now for `configuration` when it has none.
    private func client(for configuration: UnleashConfiguration) -> MadeClient {
        let session = session
        let storage = storage
        return client.withLock { client in
            if let client {
                return client
            }
            // A poller of its own, as the client takes no storage provider but does take a poller.
            let poller = Poller(
                refreshInterval: configuration.refreshIntervalSeconds,
                unleashUrl: configuration.frontendURL,
                apiKey: configuration.clientKey,
                session: session,
                storageProvider: storage,
                appName: configuration.appName,
                connectionId: UUID()
            )
            let made = MadeClient(client: UnleashClientBase(
                unleashUrl: configuration.frontendURL.absoluteString,
                clientKey: configuration.clientKey,
                refreshInterval: configuration.refreshIntervalSeconds,
                appName: configuration.appName,
                environment: configuration.environment,
                poller: poller
            ))
            client = made
            return made
        }
    }
}

// @unchecked for the reason the service is: the SDK locks the client's state itself.
/// The SDK client a service made.
private struct MadeClient: @unchecked Sendable {
    let client: UnleashClientBase
}

extension Container {
    // Unique, a service for each vendor: each holds the SDK client its vendor's first start makes,
    // and stops it when its vendor is released.
    /// The Unleash SDK client an ``UnleashVendor`` reads, one for each vendor.
    ///
    /// A vendor resolves it once, when it is made, and hands it its configuration with each start;
    /// the first start makes the SDK's client from it. A test that makes a vendor inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered. Register a
    /// mock:
    ///
    /// ```swift
    /// Container.unleashService.register { service }
    /// ```
    ///
    /// or opt into the SDK's client with `Container.unleashService.useProduction()`, and register
    /// `Container.unleashPollerSession` to answer its requests.
    public static let unleashService = Factory {
        _UnleashService() as any UnleashService
    }
}
#endif
