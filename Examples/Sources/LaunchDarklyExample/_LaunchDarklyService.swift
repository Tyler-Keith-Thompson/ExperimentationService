#if canImport(LaunchDarkly)
import Afluent
import DependencyInjection
import Foundation
import LaunchDarkly
import Synchronization

// The SDK keeps one client per process, reached through `LDClient.get()`, rather than one per
// configuration. A service's identify starts it when the process has none; the service then owns it
// and closes it when released. When another service started it, this one switches its context and
// leaves it running when released.
//
// @unchecked because the SDK's client is a class it never marks Sendable. It guards its own state:
// this type reads flags through `jsonVariation`, and calls `identify`, `observeAll`,
// `stopObserving` and `close`, each of which goes through the SDK's own queues and locks (read in
// 11.8.1's source). The client itself sits behind a Mutex, as a variation reads it synchronously
// while an identify may be setting it.
final class _LaunchDarklyService: LaunchDarklyService, @unchecked Sendable {
    private let configuration: LaunchDarklyConfiguration
    private let starter: any LaunchDarklyClientStarter
    private let client = Mutex<ObservedClient?>(nil)
    private let flagChanges = PassthroughSubject<String>()
    // AFLU-90: a send that resumes a consumer while that consumer's task is being cancelled can
    // deadlock in Afluent's SubjectBroadcaster, and every cancelled FlagClient.values consumer is
    // one: swift-async-algorithms' merge cancels the child waiting in this subject's next(). The SDK
    // calls the flag observer on the main thread, so every send hops to this serial queue, which
    // keeps the main thread out of that deadlock and the keys in order. The queue's thread, from
    // Dispatch's pool, can still stall until the Afluent fix ships.
    private let sends = DispatchQueue(label: "LaunchDarklyExample._LaunchDarklyService.sends")
    // The SDK holds observers' owners weakly and drops their handlers when the owner goes, so the
    // owner lives exactly as long as this service.
    private let observerOwner = ObserverOwner()
    // Starting is a check-then-act across an await (is there a client yet?), so identifies run one
    // at a time; an actor would let a second start in while the first waits for its flags.
    private let identifies = SerialTaskQueue()

    init(configuration: LaunchDarklyConfiguration) {
        self.configuration = configuration
        starter = Container.launchDarklyClientStarter()
    }

    // `changes` ends here, when the vendor holding the service is released, rather than leaving
    // listeners suspended until their tasks are cancelled. An identify in flight holds the service,
    // so this runs only once none is.
    deinit {
        if let observed = client.withLock({ $0 }) {
            observed.client.stopObserving(owner: observerOwner)
            // `close` closes whatever client the process has, so only the one this service
            // started, and only while it is still the process's.
            if observed.isOwned, LDClient.get() === observed.client {
                observed.client.close()
            }
        }
        // The subject, not `self`, which is going; queued after any keys still to send.
        let flagChanges = flagChanges
        sends.async {
            flagChanges.send(completion: .finished)
        }
    }

    var changes: AnyAsyncSequence<String> {
        flagChanges.eraseToAnyAsyncSequence()
    }

    func variation(forKey key: String) -> LDValue {
        client.withLock { $0?.client }?.jsonVariation(forKey: key, defaultValue: .null) ?? .null
    }

    // The work and the queued job hold the service strongly, so it outlives an identify in flight.
    // That ends: the SDK calls back exactly once, within the start wait, which the configuration
    // keeps above zero. A cancelled caller doesn't cancel the queued job.
    func identify(_ context: LDContext) -> any AsynchronousUnitOfWork<Void> {
        DeferredTask { [self] in
            try await identifies.enqueue { [self] in
                let process = LDClient.get()
                if let observed = client.withLock({ $0 }), observed.client === process {
                    try await switchContext(of: observed.client, to: context)
                } else if let process {
                    // Another service started the process's client, or this one's was closed and
                    // started again: switch it, and leave closing it to whoever started it.
                    observe(process, isOwned: false)
                    try await switchContext(of: process, to: context)
                } else {
                    try await start(for: context)
                }
            }
        }
    }

    /// Starts the SDK's client for `context` and listens to its flag changes.
    private func start(for context: LDContext) async throws {
        // A SingleValueSubject bridges the SDK's callback: a continuation would too, but would trap
        // should the callback ever come twice.
        let started = SingleValueSubject<Bool>()
        starter.start(config: configuration.ldConfig, context: context, startWaitSeconds: configuration.startWaitSeconds) { timedOut in
            try? started.send(timedOut)
        }
        let timedOut = try await started.execute()
        // The SDK has made its client by the time it calls back, whether or not the flags came.
        guard let started = LDClient.get() else {
            throw LaunchDarklyStartError.failed
        }
        observe(started, isOwned: true)
        if timedOut {
            throw LaunchDarklyStartError.timedOut
        }
    }

    /// Makes `observed` the client this service reads, and sends the key of each flag it changes
    /// on ``changes``.
    private func observe(_ observed: LDClient, isOwned: Bool) {
        let previous = client.withLock { client in
            defer { client = ObservedClient(client: observed, isOwned: isOwned) }
            return client
        }
        previous?.client.stopObserving(owner: observerOwner)
        let flagChanges = flagChanges
        let sends = sends
        observed.observeAll(owner: observerOwner) { changed in
            let keys = changed.keys.sorted()
            sends.async {
                for key in keys {
                    flagChanges.send(key)
                }
            }
        }
    }

    /// Switches the started `client` to `context`, waiting for its flags.
    private func switchContext(of client: LDClient, to context: LDContext) async throws {
        let identified = SingleValueSubject<IdentifyResult>()
        client.identify(context: context, timeout: configuration.startWaitSeconds) { result in
            try? identified.send(result)
        }
        switch try await identified.execute() {
        case .complete:
            return
        case .timeout:
            throw LaunchDarklyStartError.timedOut
        case .error:
            throw LaunchDarklyStartError.failed
        case .shed:
            throw LaunchDarklyStartError.superseded
        }
    }
}

// @unchecked for the reason the service is: the SDK locks the client's state itself.
/// The SDK's client a service reads, and whether that service started it.
private struct ObservedClient: @unchecked Sendable {
    let client: LDClient
    let isOwned: Bool
}

/// The owner the SDK ties a service's flag observer to.
private final class ObserverOwner: Sendable {}

extension Container {
    /// The LaunchDarkly SDK as a ``LaunchDarklyVendor`` reads it, one service for each vendor, for a
    /// configuration.
    ///
    /// A vendor resolves it once, when it is made. A test that makes a vendor inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered. Register a
    /// mock:
    ///
    /// ```swift
    /// Container.launchDarklyService.register { _ in service }
    /// ```
    public static let launchDarklyService = Factory { (configuration: LaunchDarklyConfiguration) in
        _LaunchDarklyService(configuration: configuration) as any LaunchDarklyService
    }
}
#endif
