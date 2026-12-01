#if canImport(Statsig)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation
import Statsig

// Each service makes its own StatsigClient rather than using the SDK's static `Statsig`, which
// belongs to the app: so the service owns it, shuts it down when released, and never shuts down or
// reconfigures the app's.
//
// @unchecked because the SDK's types are classes it never marks Sendable. The SDK guards its own
// state with queues and locks (read in 1.62.10's source): this type reads values through the
// `...WithExposureLoggingDisabled` getters and the manual exposure calls, loads with
// `updateUserWithResult` and `refreshCacheWithResult`, one at a time, and shuts down once, in
// deinit.
final class _StatsigService: StatsigService, @unchecked Sendable {
    private let client: StatsigClient
    private let route: StatsigRoute
    private let session: URLSession
    private let listener: UserUpdateListener
    private let snapshot: ValueSnapshot
    private let valueChanges = PassthroughSubject<String>()
    // AFLU-90: a send that resumes a consumer while that consumer's task is being cancelled can
    // deadlock in Afluent's SubjectBroadcaster, and every cancelled FlagClient.values consumer is
    // one: swift-async-algorithms' merge cancels the child waiting in this subject's next(). The SDK
    // calls its listeners on the main thread, so every send hops to this serial queue, which keeps
    // the main thread out of that deadlock and the keys in order. The queue's thread, from
    // Dispatch's pool, can still stall until the Afluent fix ships.
    private let sends = DispatchQueue(label: "StatsigExample._StatsigService.sends")
    // A load reads which request it sent and what the SDK then holds, a check-then-act across an
    // await, so loads run one at a time; an actor would let a second start while the first waits.
    private let loads = SerialTaskQueue()

    init(configuration: StatsigConfiguration) {
        route = StatsigRoute(sdkKey: configuration.sdkKey, transport: Container.statsigTransport())
        StatsigURLProtocol.register(route)
        let sessionConfiguration = URLSessionConfiguration.default
        sessionConfiguration.protocolClasses = [StatsigURLProtocol.self] + (sessionConfiguration.protocolClasses ?? [])
        session = URLSession(configuration: sessionConfiguration)
        let client = StatsigClient(sdkKey: configuration.sdkKey, options: configuration.statsigOptions(session: session))
        self.client = client
        let valueChanges = valueChanges
        let sends = sends
        // The snapshot announces under its lock, so the keys are queued in the order of the
        // changes; queueing doesn't block, and the sends run once the lock is released.
        let snapshot = ValueSnapshot { keys in
            sends.async {
                for key in keys {
                    // AFLU-90: see `sends`.
                    valueChanges.send(key)
                }
            }
        }
        self.snapshot = snapshot
        // Weak: the client holds the listener weakly, but this closure would hold the client.
        listener = UserUpdateListener { [weak client] in
            guard let client else { return }
            snapshot.update { key in client.flagValue(forKey: key, exposing: false) }
        }
        client.addListener(listener)
    }

    // `changes` ends here, when the vendor holding the service is released, rather than leaving
    // listeners suspended until their tasks are cancelled. A load in flight holds the service, so
    // this runs only once none is.
    deinit {
        // The route goes first, so the exposures that shutting down flushes find none: they fail
        // as cancelled without reaching the transport, whose work would otherwise run on, unawaited,
        // in a container that may be gone, and the SDK keeps them for the next client with this
        // key. The client is this service's own, so shutting it down touches no one else's.
        StatsigURLProtocol.unregister(route)
        client.shutdown()
        session.finishTasksAndInvalidate()
        // The subject, not `self`, which is going; queued after any keys still to send.
        let valueChanges = valueChanges
        sends.async {
            // AFLU-90: see `sends`.
            valueChanges.send(completion: .finished)
        }
    }

    var status: StatsigVendor.Status {
        snapshot.status
    }

    var changes: AnyAsyncSequence<String> {
        valueChanges.eraseToAnyAsyncSequence()
    }

    func resolve(_ key: String) throws(VendorError) -> FlagValue? {
        let client = client
        return try snapshot.resolve(key) { key in client.flagValue(forKey: key, exposing: true) }
    }

    func updateUser(_ user: StatsigUser) -> any AsynchronousUnitOfWork<Void> {
        load(.user(user))
    }

    func refresh() -> any AsynchronousUnitOfWork<Void> {
        load(.currentUser)
    }

    // The work and the queued job hold the service strongly, so it outlives a load in flight. That
    // ends: the SDK calls a load's completion exactly once, after its request or its
    // initialization timeout. A cancelled caller doesn't cancel the queued job.
    private func load(_ load: Load) -> any AsynchronousUnitOfWork<Void> {
        DeferredTask { [self] in
            try await loads.enqueue { [self] in
                route.beginLoad()
                // A SingleValueSubject bridges the SDK's completion: a continuation would too, but
                // would trap should the completion ever come twice.
                let loaded = SingleValueSubject<StatsigVendor.Failure?>()
                let route = route
                let completion: ResultCompletionBlock = { error in
                    // The SDK says only that the load failed; its `/v1/initialize` request says why.
                    try? loaded.send(error.map { StatsigVendor.Failure($0, exchange: route.latestExchange) })
                }
                switch load {
                case .user(let user): client.updateUserWithResult(user, completion: completion)
                case .currentUser: client.refreshCacheWithResult(completion)
                }
                try record(try await loaded.execute(), after: load)
            }
        }
        .eraseToAnyUnitOfWork()
    }

    /// Records how `load` ended in ``status``.
    ///
    /// - Throws: Why the load failed, when it did.
    private func record(_ failure: StatsigVendor.Failure?, after load: Load) throws(StatsigVendor.Failure) {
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
    /// The Statsig SDK as a ``StatsigVendor`` reads it, one client for each vendor, for a
    /// configuration.
    ///
    /// A vendor resolves it once, when it is made. A test that makes a vendor inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered. Register a
    /// mock:
    ///
    /// ```swift
    /// Container.statsigService.register { _ in service }
    /// ```
    ///
    /// or opt into the SDK with `Container.statsigService.useProduction()`, and register
    /// `Container.statsigTransport` to answer its requests.
    public static let statsigService = Factory { (configuration: StatsigConfiguration) in
        _StatsigService(configuration: configuration) as any StatsigService
    }
}
#endif
