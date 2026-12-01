#if canImport(Split)
import Afluent
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
import Synchronization

// Each load makes an SDK client of its own (SplitSDKClient says why) and waits for the first of:
// the SDK's SDK_READY, a definitions request that failed on its way through the proxy, or the
// configuration's ready timeout on the vendor's clock. The SDK retries a failed request for ever,
// so a load fails at the first failure rather than waiting the retries out; run() tries again at
// the next refresh. A failed load destroys the client it made, and the service keeps answering
// from the one an earlier load made for the same subject, if any.
//
// The SDK's SDK_UPDATE never fires: with sync off after the first, nothing updates a client once
// it's ready. So a load diffs the answers of the keys resolved so far between the client it
// replaces and the one it made.
final class _SplitService: SplitService, Sendable {
    private let configuration: SplitConfiguration
    @ConstructorInjected(Container.splitClock) private var clock: AnyClock<Duration>
    @ConstructorInjected(Container.splitTransport) private var transport: any SplitTransport
    // The proxy serves from an unstructured task, which carries whatever context its first load
    // ran in, so each route takes the container the service was resolved in and puts it back
    // explicitly around the transport's work, rather than rely on what that task inherited.
    private let container: Container
    private let routes = SplitRouteTable()
    // Made by the first load, as binding a port is asynchronous; a Mutex as deinit reads it too.
    private let proxy = Mutex<SplitReverseProxy?>(nil)
    // The client that answers; a Mutex as resolving reads it on any thread.
    private let current = Mutex<SplitSDKClient?>(nil)
    // The client the latest retirement destroyed, with its route still registered. The SDK's
    // destroy only queues the flush of its impressions and events, holding the SDK's state weakly,
    // and calls back before it's sent, with nothing that says when it has been. So a retired client
    // keeps its factory and route until the next is retired, a refresh interval later or at the
    // next switch, or the service ends: one client at most, rather than every route kept until the
    // proxy stops, or a timer per client on the vendor's clock that tests would have to advance. A
    // client retired again before its flush went out loses those requests; the SDK keeps what they
    // carried in its cache, and a later client with that cache sends it.
    private let retired = Mutex<SplitSDKClient?>(nil)
    // The subject of the latest start, which a refresh loads for.
    private let latestSubject = Mutex<SplitSubject?>(nil)
    private let snapshot: ValueSnapshot
    private let valueChanges = PassthroughSubject<String>()
    // AFLU-90: a send that resumes a consumer while that consumer's task is being cancelled can
    // deadlock in Afluent's SubjectBroadcaster, and every cancelled FlagClient.values consumer is
    // one: swift-async-algorithms' merge cancels the child waiting in this subject's next(). So
    // every send hops to this serial queue, which keeps a load's thread out of that deadlock and
    // the keys in order. The queue's thread, from Dispatch's pool, can still stall until the
    // Afluent fix ships.
    private let sends = DispatchQueue(label: "SplitExample._SplitService.sends")
    // A load swaps the client that answers after waiting for the new one, a check-then-act across
    // an await, so loads run one at a time; an actor would let a second start while the first
    // waits.
    private let loads = SerialTaskQueue()

    init(configuration: SplitConfiguration) {
        self.configuration = configuration
        container = Container.current
        let valueChanges = valueChanges
        let sends = sends
        // The snapshot announces under its lock, so the keys are queued in the order of the
        // changes; queueing doesn't block, and the sends run once the lock is released.
        snapshot = ValueSnapshot { keys in
            sends.async {
                for key in keys {
                    // AFLU-90: see `sends`.
                    valueChanges.send(key)
                }
            }
        }
    }

    // `changes` ends here, when the vendor holding the service is released, rather than leaving
    // listeners suspended until their tasks are cancelled. A load in flight holds the service, so
    // this runs only once none is.
    deinit {
        // The routes go first, so the impressions destroying the client flushes find none: their
        // requests go unanswered without reaching the transport, whose work would otherwise run on,
        // unawaited, in a container that may be gone, and the SDK keeps them in its cache for the
        // next client with this SDK key and prefix.
        routes.unregisterAll()
        proxy.withLock { $0 }?.stop()
        // The subject and queue, not `self`, which is going; queued after any keys still to send,
        // once the client is destroyed, so a consumer that sees the end knows the SDK has let go.
        let valueChanges = valueChanges
        let sends = sends
        let finish: @Sendable () -> Void = {
            sends.async {
                // AFLU-90: see `sends`.
                valueChanges.send(completion: .finished)
            }
        }
        if let client = current.withLock({ $0 }) {
            client.destroy(then: finish)
        } else {
            finish()
        }
    }

    var status: SplitVendor.Status {
        snapshot.status
    }

    var changes: AnyAsyncSequence<String> {
        valueChanges.eraseToAnyAsyncSequence()
    }

    func resolve(_ key: String) throws(VendorError) -> FlagValue? {
        try snapshot.resolve(key) { key in
            // The snapshot reads only once a load has answered, and only a load that stored its
            // client answers. Read under the snapshot's lock, so a resolve can't see the status of a
            // load that stored its client after this read.
            current.withLock { $0 }?.flagValue(forKey: key)
        }
    }

    func updateContext(_ context: EvaluationContext, events: SplitVendor.LoadEvents) -> any AsynchronousUnitOfWork<Void> {
        DeferredTask { [self] in
            // Checked before queueing, so a context Split can't take changes nothing.
            let subject = try SplitSubject(validating: context)
            try await load(startingFor: subject, events: events)
        }
        .eraseToAnyUnitOfWork()
    }

    func refresh() -> any AsynchronousUnitOfWork<Void> {
        DeferredTask { [self] in
            try await load(startingFor: nil, events: nil)
        }
        .eraseToAnyUnitOfWork()
    }

    // The queued job holds the service strongly, so it outlives a load in flight. That ends: the
    // ready timeout bounds the wait. A cancelled caller doesn't cancel the queued job, which runs
    // once queued; the work throws without queueing it when its caller was cancelled first. So
    // `events` are called from the job, where they mark a load that ran.
    private func load(startingFor subject: SplitSubject?, events: SplitVendor.LoadEvents?) async throws {
        try await loads.enqueue { [self] in
            events?.began()
            defer { events?.ended() }
            if let subject {
                latestSubject.withLock { $0 = subject }
            }
            guard let loading = subject ?? latestSubject.withLock({ $0 }) else {
                // A refresh before any start: there is no one to load for.
                return
            }
            let client: SplitSDKClient
            do throws(SplitVendor.Failure) {
                client = try await makeReadyClient(for: loading)
            } catch {
                record(error, loading: loading, switching: subject != nil)
                throw error
            }
            adopt(client, switching: subject != nil)
        }
    }

    /// An SDK client for `subject` whose definitions have loaded.
    ///
    /// - Throws: Why the client didn't get ready, after destroying it.
    private func makeReadyClient(for subject: SplitSubject) async throws(SplitVendor.Failure) -> SplitSDKClient {
        let proxy = try await runningProxy()
        // Fixed before the client sends anything, so a test that has seen a request can advance
        // the clock past it whether or not the timer below is asleep yet; Afluent's `timeout`
        // counts from when it starts instead. Past it, not to it: a TestClock suspends a sleeper
        // that arrives after the advance with its deadline equal to now.
        let deadline = clock.now.advanced(by: configuration.readyTimeout)
        let route = SplitRoute(transport: transport, container: container)
        routes.register(route)
        guard let client = SplitSDKClient(
            configuration: configuration,
            subject: subject,
            endpoints: proxy.endpoints(for: route),
            route: route
        ) else {
            routes.unregister(route)
            throw .sdkUnavailable
        }
        // The route's outcome takes the first of the SDK's readiness, a failed definitions request
        // and this deadline.
        let clock = clock
        let timer = Task {
            guard (try? await clock.sleep(until: deadline)) != nil else {
                return
            }
            route.expire()
        }
        defer { timer.cancel() }
        // The queued job that waits is never cancelled, and the timer sends an outcome in the end,
        // so the wait throws nothing; were it cancelled, it would count as the timeout.
        let failure: SplitVendor.Failure?
        do {
            failure = try await route.outcome.execute()
        } catch {
            failure = .timedOut
        }
        if let failure {
            // The route goes first, so the client's retries go nowhere while it's destroyed.
            routes.unregister(route)
            client.destroy {}
            throw failure
        }
        return client
    }

    /// The service's proxy, started now if no load has started it.
    private func runningProxy() async throws(SplitVendor.Failure) -> SplitReverseProxy {
        // Only a load calls this, so one call runs at a time.
        let held = proxy.withLock { $0 }
        if let held, held.isListening {
            return held
        }
        // iOS can take a listening socket back while the app is suspended, so a proxy that no
        // longer listens is replaced. Clients made before keep its port, but sync no more.
        held?.stop()
        let started = try await SplitReverseProxy.start(routing: routes)
        proxy.withLock { $0 = started }
        return started
    }

    /// Makes `client` the one that answers, destroys the one it replaces, and diffs the followed
    /// keys' answers between them.
    private func adopt(_ client: SplitSDKClient, switching: Bool) {
        let replaced = current.withLock { current in
            defer { current = client }
            return current
        }
        snapshot.update { key in client.flagValue(forKey: key) }
        // A consumer that resolved while a switch loaded heard the old subject's answer. The diff
        // compares with the answers announced before, so it sends no key the new subject answers as
        // the old one did. So every key resolved so far goes out again after a switch, and whenever
        // the vendor starts or stops answering; extra keys are allowed.
        snapshot.record(.ready, announcingAll: switching)
        retire(replaced)
    }

    /// Records that a load for `subject` failed with `failure`, keeping the client that answers
    /// only when it answers for that subject.
    private func record(_ failure: SplitVendor.Failure, loading subject: SplitSubject, switching: Bool) {
        let held = current.withLock { $0 }
        if let held, held.subject == subject {
            snapshot.record(.stale(failure), announcingAll: switching)
            return
        }
        // The client held, if any, answers for someone else: the status stops the vendor answering
        // first, so no resolve reads it once it's gone.
        snapshot.record(.failed(failure), announcingAll: switching)
        current.withLock { $0 = nil }
        retire(held)
    }

    /// Destroys `client`, and keeps it and its route until the next client is retired or the
    /// service ends, so the impressions and events its destroy flushes reach Split.
    private func retire(_ client: SplitSDKClient?) {
        guard let client else {
            return
        }
        let earlier = retired.withLock { retired in
            defer { retired = client }
            return retired
        }
        client.destroy {}
        if let earlier {
            routes.unregister(earlier.route)
        }
    }
}

extension Container {
    /// The Split SDK as a ``SplitVendor`` reads it, through SDK clients of the vendor's own, for a
    /// configuration.
    ///
    /// A vendor resolves it once, when it is made. A test that makes a vendor inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered. Register a
    /// mock:
    ///
    /// ```swift
    /// Container.splitService.register { _ in service }
    /// ```
    ///
    /// or opt into the SDK with `Container.splitService.useProduction()`, and register
    /// `Container.splitTransport` to answer its requests and `Container.splitClock`.
    public static let splitService = Factory { (configuration: SplitConfiguration) in
        _SplitService(configuration: configuration) as any SplitService
    }
}
#endif
