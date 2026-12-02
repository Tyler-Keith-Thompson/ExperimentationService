#if canImport(Statsig)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation
import Statsig
import Synchronization

// Each service makes its own StatsigClient rather than using the SDK's static `Statsig`, which
// belongs to the app: so the service owns it, shuts it down when released, and never shuts down or
// reconfigures the app's.
//
// @unchecked because the SDK's types are classes it never marks Sendable. The SDK guards its own
// state with queues and locks (read in 1.62.10's source): this type reads values through the
// `...WithExposureLoggingDisabled` getters and the manual exposure calls, loads with
// `updateUserWithResult` and `refreshCacheWithResult`, one at a time, and shuts down once, in
// deinit.
//
// The client, its session and route are made by the first load, from the configuration that load
// is handed: the service is one per vendor, and its vendor hands it the same configuration every
// time.
final class _StatsigService: StatsigService, @unchecked Sendable {
    @ConstructorInjected(Container.statsigTransport) private var transport: any StatsigTransport
    // The container the service was resolved in, which the route its first load makes keeps for
    // the transport's work. The load already runs there, in a job of the load queue, whose task
    // was made with the service; naming the container keeps the route in it should the setup ever
    // move out of the queue.
    private let container: Container
    // Made by the first load; a Mutex as resolving and deinit read it on any thread.
    private let setup = Mutex<Setup?>(nil)
    private let snapshot: ValueSnapshot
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
        // The route goes first, so the exposures that shutting down flushes find none: they fail
        // as cancelled without reaching the transport, whose work would otherwise run on, unawaited,
        // in a container that may be gone, and the SDK keeps them for the next client with this
        // key. The client is this service's own, so shutting it down touches no one else's.
        if let setup = setup.withLock({ $0 }) {
            StatsigURLProtocol.unregister(setup.route)
            setup.client.shutdown()
            setup.session.finishTasksAndInvalidate()
        }
        valueChanges.send(completion: .finished)
    }

    var status: StatsigVendor.Status {
        snapshot.status
    }

    var changes: AnyAsyncSequence<String> {
        valueChanges.eraseToAnyAsyncSequence()
    }

    func resolve(_ key: String) throws(VendorError) -> FlagValue? {
        try snapshot.resolve(key) { key in
            // The snapshot reads only once a load has answered, and every load makes the client
            // before it sends. Read under the snapshot's lock, so a resolve can't see the status of
            // a load that made the client after this read.
            setup.withLock { $0 }?.client.flagValue(forKey: key, exposing: true)
        }
    }

    func updateUser(
        _ user: StatsigUser,
        configuration: StatsigConfiguration,
        events: StatsigVendor.LoadEvents
    ) -> any AsynchronousUnitOfWork<Void> {
        load(.user(user), configuration: configuration, events: events)
    }

    func refresh(configuration: StatsigConfiguration) -> any AsynchronousUnitOfWork<Void> {
        load(.currentUser, configuration: configuration, events: nil)
    }

    // The work and the queued job hold the service strongly, so it outlives a load in flight. That
    // ends: the SDK calls a load's completion exactly once, after its request or its
    // initialization timeout. A cancelled caller doesn't cancel the queued job, which runs once
    // the work has queued it; the work throws without queueing it when its caller was cancelled
    // first. So `events` are called from the job, where they mark a load that ran.
    private func load(
        _ load: Load,
        configuration: StatsigConfiguration,
        events: StatsigVendor.LoadEvents?
    ) -> any AsynchronousUnitOfWork<Void> {
        DeferredTask { [self] in
            try await loads.enqueue { [self] in
                events?.began()
                defer { events?.ended() }
                let setup = setUp(for: configuration)
                let client = setup.client
                let route = setup.route
                route.beginLoad()
                // A SingleValueSubject bridges the SDK's completion: a continuation would too, but
                // would trap should the completion ever come twice.
                let loaded = SingleValueSubject<StatsigVendor.Failure?>()
                let completion: ResultCompletionBlock = { error in
                    // The SDK says only that the load failed; its `/v1/initialize` request says why.
                    try? loaded.send(error.map { StatsigVendor.Failure($0, exchange: route.latestExchange) })
                }
                switch load {
                case .user(let user): client.updateUserWithResult(user, completion: completion)
                case .currentUser: client.refreshCacheWithResult(completion)
                }
                try record(try await loaded.execute(), after: load, by: client)
            }
        }
        .eraseToAnyUnitOfWork()
    }

    /// The client, session and route this service made, made now from `configuration` when no
    /// load has made them.
    ///
    /// Only a load calls it, so one call runs at a time.
    private func setUp(for configuration: StatsigConfiguration) -> Setup {
        if let setup = setup.withLock({ $0 }) {
            return setup
        }
        let route = withContainer(container) { StatsigRoute(sdkKey: configuration.sdkKey, transport: transport) }
        StatsigURLProtocol.register(route)
        let sessionConfiguration = URLSessionConfiguration.default
        sessionConfiguration.protocolClasses = [StatsigURLProtocol.self] + (sessionConfiguration.protocolClasses ?? [])
        let session = URLSession(configuration: sessionConfiguration)
        let client = StatsigClient(sdkKey: configuration.sdkKey, options: configuration.statsigOptions(session: session))
        let snapshot = snapshot
        // Weak: the client holds the listener weakly, but this closure would hold the client.
        let listener = UserUpdateListener { [weak client] in
            guard let client else { return }
            snapshot.update { key in client.flagValue(forKey: key, exposing: false) }
        }
        client.addListener(listener)
        let made = Setup(client: client, route: route, session: session, listener: listener)
        setup.withLock { $0 = made }
        return made
    }

    /// Records how `load`, through `client`, ended in ``status``.
    ///
    /// - Throws: Why the load failed, when it did.
    private func record(
        _ failure: StatsigVendor.Failure?,
        after load: Load,
        by client: StatsigClient
    ) throws(StatsigVendor.Failure) {
        let status: StatsigVendor.Status = if let failure {
            if client.holdsValues { .stale(failure) } else { .failed(failure) }
        } else {
            .ready
        }
        // The listener has already sent the keys whose values this load changed, but a consumer
        // that resolved meanwhile may have heard nothing it can trust: its default, while
        // resolving threw, or, during a switch, an answer from the store the SDK had already moved
        // to the new user, whose values it may not hold yet. The listener diffs against the answers
        // announced before, so it sends no key the new user answers as the old one did. So every
        // key resolved so far goes out again after a switch, and whenever the vendor starts or
        // stops answering; extra keys are allowed.
        snapshot.record(status, announcingAll: load.switchesUser)
        if let failure {
            throw failure
        }
    }
}

// @unchecked for the reason the service is: the SDK's client is a class it never marks Sendable,
// and guards its own state.
/// What a service makes from its configuration at its first load.
private struct Setup: @unchecked Sendable {
    /// The service's own SDK client.
    let client: StatsigClient
    /// Where the client's requests go.
    let route: StatsigRoute
    /// The session the client sends over.
    let session: URLSession
    /// The listener the client calls after each load, held here as the client holds it weakly.
    let listener: UserUpdateListener
}

/// What a load loads.
private enum Load: Sendable {
    /// Switches to the user, then loads their values.
    case user(StatsigUser)
    /// Loads the current user's values again.
    case currentUser

    /// Whether the load switches the SDK to another user.
    fileprivate var switchesUser: Bool {
        switch self {
        case .user: true
        case .currentUser: false
        }
    }
}

extension StatsigClient {
    /// Whether the SDK answers from values it loaded or cached for the current user, rather than
    /// with defaults.
    fileprivate var holdsValues: Bool {
        switch getEvaluationSource() {
        case .Network, .NetworkNotModified, .Cache, .Bootstrap: true
        case .Uninitialized, .Loading, .NoValues, .InvalidBootstrap: false
        }
    }
}

extension StatsigVendor.Failure {
    /// Why a load that failed with `error`, and whose latest `/v1/initialize` request came to
    /// `exchange`, failed.
    fileprivate init(_ error: StatsigClientError, exchange: LoadExchange?) {
        guard error.code != .initTimeoutExpired else {
            self = .timedOut
            return
        }
        switch exchange {
        case .responded(let statusCode):
            switch statusCode {
            // The SDK failed a load that got a success: it couldn't read the body as JSON.
            case 200 ..< 300: self = .malformedResponse
            case 401, 403: self = .unauthorized
            case 429: self = .rateLimited
            case 500 ..< 600: self = .serverError
            default: self = .unexpectedStatus
            }
        // No request at all failed too: the SDK sends none it can't build.
        case .unreachable, nil:
            self = .unreachable
        }
    }
}

extension Container {
    // Unique, a service for each vendor: each makes its own SDK client and shuts it down when its
    // vendor is released.
    /// The Statsig SDK as a ``StatsigVendor`` reads it, one client for each vendor.
    ///
    /// A vendor resolves it once, when it is made, and hands it its configuration with each load;
    /// the first load makes the SDK's client from it. A test that makes a vendor inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered. Register a
    /// mock:
    ///
    /// ```swift
    /// Container.statsigService.register { service }
    /// ```
    ///
    /// or opt into the SDK with `Container.statsigService.useProduction()`, and register
    /// `Container.statsigTransport` to answer its requests.
    public static let statsigService = Factory {
        _StatsigService() as any StatsigService
    }
}
#endif
