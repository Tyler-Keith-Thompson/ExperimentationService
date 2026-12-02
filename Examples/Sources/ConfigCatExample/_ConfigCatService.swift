#if canImport(ConfigCat)
import Afluent
import ConfigCat
import DependencyInjection
import FeatureFlags
import Foundation
import Synchronization

// ConfigCatClient.get keeps one client per SDK key, process-wide, and hands back one that already
// holds the key, with the options it was made with, ignoring the ones given. So a service relies
// on, and closes, only a client it made: one whose hooks are its options' hooks, as the SDK gives a
// client it makes the hooks of the options it was made from (11.3.2's ConfigCatClient.get and
// init). While a client the service didn't make holds the key, the service's loads fail with
// sdkKeyInUse and leave that client alone. Each load asks again, so the service makes its own once
// the other is released. Closing it in deinit also drops it from the SDK's registry.
//
// @unchecked because ConfigCatClientSnapshot, ConfigCatUser and ConfigCatOptions are classes the
// SDK doesn't mark Sendable; the SDK marks its client `@unchecked Sendable`, guarding its state with
// its own locks (read in 11.3.2's source). This type makes a snapshot or a user only to read it at
// once, on the thread that made it, reads the options only in a load, loads one at a time, and
// closes its client once, in deinit.
//
// The SDK key, options and route come from the configuration the first load is handed: the service
// is one per vendor, and its vendor hands it the same configuration every time.
final class _ConfigCatService: ConfigCatService, @unchecked Sendable {
    @ConstructorInjected(Container.configCatTransport) private var transport: any ConfigCatTransport
    // The container the service was resolved in, which the route its first load makes keeps for
    // the transport's work. The load already runs there, in a job of the load queue, whose task
    // was made with the service; naming the container keeps the route in it should the setup ever
    // move out of the queue.
    private let container: Container
    // Made by the first load; a Mutex as deinit reads it too.
    private let setup = Mutex<Setup?>(nil)
    // The client this service made, once a load has; a Mutex as resolving reads it on any thread.
    private let client = Mutex<ConfigCatClient?>(nil)
    private let snapshot: ValueSnapshot
    private let configChanged = ConfigChangedSignal()
    private let valueChanges = PassthroughSubject<String>()
    // A load reads which request it sent and what the SDK then holds, a check-then-act across an
    // await, so loads run one at a time; an actor would let a second start while the first waits.
    private let loads = SerialTaskQueue()

    init() {
        container = Container.current
        let valueChanges = valueChanges
        // The snapshot announces under its lock, so the keys go out in the order of the changes.
        // Sending there is safe: a send only buffers the keys and resumes the waiting consumers,
        // never running their code or taking a lock of the vendor's.
        snapshot = ValueSnapshot { keys in
            for key in keys {
                valueChanges.send(key)
            }
        }
    }

    // `changes` ends here, when the vendor holding the service is released, rather than leaving
    // listeners suspended until their tasks are cancelled. A load in flight holds the service, so
    // this runs only once none is.
    deinit {
        // The route goes first, so a request the closed client still had in flight fails as
        // cancelled without reaching the transport, whose work would otherwise run on, unawaited,
        // in a container that may be gone. Unregistering leaves alone a route another service
        // registered for the key, as this one registers only once it has made its client.
        if let route = setup.withLock({ $0 })?.route {
            ConfigCatURLProtocol.unregister(route)
        }
        client.withLock { $0 }?.close()
        valueChanges.send(completion: .finished)
    }

    var status: ConfigCatVendor.Status {
        snapshot.status
    }

    var changes: AnyAsyncSequence<String> {
        valueChanges.eraseToAnyAsyncSequence()
    }

    func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue? {
        try snapshot.resolve(key, in: context) { key, context in
            // The snapshot reads only once a load has answered, and only a load through the client
            // this service made answers, so the client is there. Read under the snapshot's lock,
            // so a resolve can't see the status of a load that stored its client after this read.
            client.withLock { $0 }?.snapshot().flagValue(forKey: key, user: ConfigCatUser(context))
        }
    }

    func updateContext(
        _ context: EvaluationContext,
        configuration: ConfigCatConfiguration,
        events: ConfigCatVendor.LoadEvents
    ) -> any AsynchronousUnitOfWork<Void> {
        load(startingFor: context, configuration: configuration, events: events)
    }

    func refresh(configuration: ConfigCatConfiguration) -> any AsynchronousUnitOfWork<Void> {
        load(startingFor: nil, configuration: configuration, events: nil)
    }

    // The work and the queued job hold the service strongly, so it outlives a load in flight. That
    // ends: the SDK calls forceRefresh's completion exactly once, after its request, or at once
    // when the client is closed. A cancelled caller doesn't cancel the queued job, which runs once
    // the work has queued it; the work throws without queueing it when its caller was cancelled
    // first. So `events` are called from the job, where they mark a load that ran.
    private func load(
        startingFor context: EvaluationContext?,
        configuration: ConfigCatConfiguration,
        events: ConfigCatVendor.LoadEvents?
    ) -> any AsynchronousUnitOfWork<Void> {
        DeferredTask { [self] in
            try await loads.enqueue { [self] in
                events?.began()
                defer { events?.ended() }
                let setup = setUp(for: configuration)
                let route = setup.route
                route.beginLoad()
                if let context {
                    snapshot.start(for: context)
                }
                let client: ConfigCatClient
                do throws(ConfigCatVendor.Failure) {
                    client = try ownClient(with: setup)
                } catch {
                    // The service has never had a client, so it holds no config to diff or answer
                    // from, and the status it leaves answers no more than the one before.
                    snapshot.record(.failed(error), announcingAll: false)
                    throw error
                }
                // A SingleValueSubject bridges the SDK's completion: a continuation would too, but
                // would trap should the completion ever come twice.
                let refreshed = SingleValueSubject<ConfigCatVendor.Failure?>()
                client.forceRefresh { result in
                    // The SDK's error code says what failed; the request says which status came back.
                    try? refreshed.send(result.success ? nil : ConfigCatVendor.Failure(result.errorCode, exchange: route.latestExchange))
                }
                try record(try await refreshed.execute(), from: client, switching: context != nil)
            }
        }
        .eraseToAnyUnitOfWork()
    }

    /// The SDK key, options and route this service made, made now from `configuration` when no
    /// load has made them.
    ///
    /// Only a load calls it, so one call runs at a time.
    private func setUp(for configuration: ConfigCatConfiguration) -> Setup {
        if let setup = setup.withLock({ $0 }) {
            return setup
        }
        let sessionConfiguration = URLSessionConfiguration.default
        sessionConfiguration.protocolClasses = [ConfigCatURLProtocol.self] + (sessionConfiguration.protocolClasses ?? [])
        let options = configuration.configCatOptions(sessionConfiguration: sessionConfiguration)
        // The SDK calls its hooks while it holds its hooks' lock, and a resolve holds the
        // snapshot's lock while the SDK takes that one, so the hook takes no lock of the vendor's:
        // it only marks the config changed, and the load that downloaded it diffs the values.
        let configChanged = configChanged
        options.hooks.addOnConfigChanged { _, _ in configChanged.raise() }
        let made = Setup(
            sdkKey: configuration.sdkKey,
            options: options,
            route: withContainer(container) { ConfigCatRoute(sdkKey: configuration.sdkKey, transport: transport) }
        )
        setup.withLock { $0 = made }
        return made
    }

    /// The client this service made for the SDK key of `setup`, made now when no client holds the
    /// key.
    ///
    /// Only a load calls it, so one call runs at a time.
    ///
    /// - Throws: ``ConfigCatVendor/Failure/sdkKeyInUse`` when a client this service didn't make
    ///   holds the key.
    private func ownClient(with setup: Setup) throws(ConfigCatVendor.Failure) -> ConfigCatClient {
        if let client = client.withLock({ $0 }) {
            return client
        }
        let candidate = ConfigCatClient.get(sdkKey: setup.sdkKey, options: setup.options)
        guard candidate.hooks === setup.options.hooks else {
            throw .sdkKeyInUse
        }
        // Registered only now, so the requests of the client that held the key until now kept
        // going through its own service's route.
        ConfigCatURLProtocol.register(setup.route)
        client.withLock { $0 = candidate }
        return candidate
    }

    /// Diffs the followed values when the config or the start context changed, and records how the
    /// load through `client` ended in ``status``.
    ///
    /// - Throws: Why the load failed, when it did.
    private func record(
        _ failure: ConfigCatVendor.Failure?,
        from client: ConfigCatClient,
        switching: Bool
    ) throws(ConfigCatVendor.Failure) {
        // One snapshot for every read, so the diff sees one config. A 304 changes nothing, so it
        // leaves the hook unraised and reads nothing.
        let current = client.snapshot()
        if configChanged.lower() || switching {
            snapshot.update { key, context in
                current.flagValue(forKey: key, user: ConfigCatUser(context))
            }
        }
        let status: ConfigCatVendor.Status = if let failure {
            if current.cacheState == .noFlagData { .failed(failure) } else { .stale(failure) }
        } else {
            .ready
        }
        // A consumer that resolved while a switch loaded heard nothing it can trust: the new
        // context's answer from the old config. The diff compares with the answers announced
        // before, so it sends no key the new context answers as the old one did. So every key
        // resolved so far goes out again after a switch, and whenever the vendor starts or stops
        // answering; extra keys are allowed.
        snapshot.record(status, announcingAll: switching)
        if let failure {
            throw failure
        }
    }
}

// @unchecked for the reason the service is: the options are a class the SDK doesn't mark Sendable,
// and the service reads them only in a load.
/// What a service makes from its configuration at its first load.
private struct Setup: @unchecked Sendable {
    /// The SDK key its client is for.
    let sdkKey: String
    /// The options its client is made with, whose hooks tell its client from another's.
    let options: ConfigCatOptions
    /// Where its client's requests go.
    let route: ConfigCatRoute
}

/// Whether the SDK has reported a new config since a load last looked.
private final class ConfigChangedSignal: Sendable {
    private let changed = Atomic(false)

    /// Marks the config changed.
    func raise() {
        changed.store(true, ordering: .sequentiallyConsistent)
    }

    /// Clears the mark.
    ///
    /// - Returns: Whether the config had changed.
    func lower() -> Bool {
        changed.exchange(false, ordering: .sequentiallyConsistent)
    }
}

extension ConfigCatVendor.Failure {
    /// Why a load whose refresh failed with `code`, and whose latest config request came to
    /// `exchange`, failed.
    fileprivate init(_ code: RefreshErrorCode, exchange: DownloadExchange?) {
        switch code {
        case .invalidSdkKey:
            self = .invalidSDKKey
        case .invalidHttpResponseContent:
            self = .malformedResponse
        case .httpRequestTimeout:
            self = .timedOut
        case .unexpectedHttpResponse:
            switch exchange {
            case .responded(429): self = .rateLimited
            case .responded(500 ..< 600): self = .serverError
            default: self = .unexpectedStatus
            }
        case .httpRequestFailure:
            self = .unreachable
        // None of these comes from a refresh of this vendor's: it never sets the client offline
        // or local-only, and the SDK gives `none` and `unexpectedError` for no failed refresh. A
        // load that reached ConfigCat answers otherwise, so these read as no answer.
        case .offlineClient, .localOnlyClient, .unexpectedError, .none:
            self = .unreachable
        @unknown default:
            self = .unreachable
        }
    }
}

extension Container {
    // Unique, a service for each vendor: each makes and closes its own vendor's client, which the
    // sdkKeyInUse check tells from any other by its options' hooks.
    /// The ConfigCat SDK as a ``ConfigCatVendor`` reads it, through a client of the vendor's own.
    ///
    /// A vendor resolves it once, when it is made, and hands it its configuration with each load;
    /// the first load makes the client's options from it. A test that makes a vendor inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered. Register a
    /// mock:
    ///
    /// ```swift
    /// Container.configCatService.register { service }
    /// ```
    ///
    /// or opt into the SDK with `Container.configCatService.useProduction()`, and register
    /// `Container.configCatTransport` to answer its requests.
    public static let configCatService = Factory {
        _ConfigCatService() as any ConfigCatService
    }
}
#endif
