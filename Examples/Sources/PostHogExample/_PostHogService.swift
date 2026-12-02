#if canImport(PostHog)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation
import PostHog
import Synchronization

// Each service makes its own SDK instance with `PostHogSDK.with`, rather than using
// `PostHogSDK.shared`, which belongs to the app: so the service owns it, closes it when released,
// and never closes or reconfigures the app's. The SDK keeps one store on disk per project token,
// though, so two instances for one token share a person; FlagsURLProtocol's registry keeps one
// route per token for the same reason.
//
// @unchecked because the SDK's types are classes it never marks Sendable. The SDK guards its own
// state with locks (read in 4.2.1's source): this type reads flags through `getFeatureFlagResult`
// and `getAllFeatureFlags`, switches person with `reset`, `identify` and the person properties
// for flags, loads with `reloadFeatureFlags`, and closes once, in deinit.
//
// The instance and its route are made by the first identify, from the configuration that identify
// is handed: the service is one per vendor, and its vendor hands it the same configuration every
// time.
final class _PostHogService: PostHogService, @unchecked Sendable {
    @ConstructorInjected(Container.postHogTransport) private var transport: any PostHogTransport
    // The container the service was resolved in, which the route its first identify makes keeps
    // for the transport's work. The identify already runs there, in a job of the identify queue,
    // whose task was made with the service; naming the container keeps the route in it should the
    // setup ever move out of the queue.
    private let container: Container
    // Made by the first identify; a Mutex as reading flags and deinit read it on any thread.
    private let setup = Mutex<Setup?>(nil)
    private let currentStatus = Mutex<PostHogVendor.Status>(.notLoaded)
    private let flagChanges = PassthroughSubject<String>()
    // Switching person is a check-then-act across an await (who is the SDK's person now?), so
    // identifies run one at a time; an actor would let a second start in while the first waits for
    // its flags.
    private let identifies = SerialTaskQueue()

    init() {
        container = Container.current
    }

    // `changes` ends here, when the vendor holding the service is released, rather than leaving
    // listeners suspended until their tasks are cancelled. An identify in flight holds the service,
    // so this runs only once none is.
    deinit {
        if let setup = setup.withLock({ $0 }) {
            setup.subscription.unsubscribe()
            // The route goes first, so a request the close starts, or one still in flight, finds
            // no route and fails as cancelled rather than running its transport in a container
            // that may already be finished.
            FlagsURLProtocol.unregister(setup.route)
            // The instance is this service's own, so closing it touches no one else's.
            setup.sdk.close()
        }
        flagChanges.send(completion: .finished)
    }

    var status: PostHogVendor.Status {
        currentStatus.withLock { $0 }
    }

    var changes: AnyAsyncSequence<String> {
        flagChanges.eraseToAnyAsyncSequence()
    }

    func value(forKey key: String) -> FlagValue? {
        setup.withLock { $0 }?.sdk.getFeatureFlagResult(key)?.flagValue
    }

    func payload(forKey key: String) -> FlagValue? {
        // A payload isn't exposure, so reading one captures no `$feature_flag_called`.
        setup.withLock { $0 }?.sdk.getFeatureFlagResult(key, sendFeatureFlagEvent: false)?.payloadValue
    }

    // The work and the queued job hold the service strongly, so it outlives an identify in flight.
    // That ends: the SDK calls a reload's callback exactly once, after its request, which its
    // session times out. A cancelled caller doesn't cancel the queued job.
    func identify(
        distinctId: String?,
        personProperties: [String: FlagValue],
        configuration: PostHogConfiguration
    ) -> any AsynchronousUnitOfWork<Void> {
        DeferredTask { [self] in
            try await identifies.enqueue { [self] in
                let setup = setUp(for: configuration)
                let sdk = setup.sdk
                // Read before the switch: a reset drops them, and the new person may not have them.
                let heldBefore = Set(PostHogFlag.all(in: sdk).keys)
                let resetPerson = switchPerson(of: sdk, to: distinctId, personProperties: personProperties)
                // A SingleValueSubject bridges the SDK's callback: a continuation would too, but
                // would trap should the callback ever come twice.
                let loaded = SingleValueSubject<Bool>()
                sdk.reloadFeatureFlags { result in
                    try? loaded.send(result.errorsLoading)
                }
                try record(loadFailed: try await loaded.execute(), resetFrom: resetPerson ? heldBefore : nil, in: setup)
            }
        }
        .eraseToAnyUnitOfWork()
    }

    /// The instance and route this service made, made now from `configuration` when no identify
    /// has made them.
    ///
    /// Only an identify calls it, so one call runs at a time.
    private func setUp(for configuration: PostHogConfiguration) -> Setup {
        if let setup = setup.withLock({ $0 }) {
            return setup
        }
        let route = withContainer(container) { FlagsRoute(projectToken: configuration.projectToken, transport: transport) }
        FlagsURLProtocol.register(route)
        let sdk = PostHogSDK.with(configuration.postHogConfig)
        // From the flags the SDK starts with, a previous launch's cache included, so the first
        // load reports only what it changes.
        let snapshot = FlagSnapshot(PostHogFlag.all(in: sdk))
        let flagChanges = flagChanges
        // Weak: the SDK holds its listeners, so a strong reference would keep it alive. The SDK
        // calls them one at a time, on the main thread, so each diff's keys go out before the
        // next diff's.
        let subscription = sdk.onFeatureFlags { [weak sdk] _ in
            guard let sdk else { return }
            for key in snapshot.replace(with: PostHogFlag.all(in: sdk)) {
                flagChanges.send(key)
            }
        }
        let made = Setup(sdk: sdk, route: route, subscription: subscription)
        setup.withLock { $0 = made }
        return made
    }

    /// Makes `distinctId` the person of `sdk`, with `personProperties` for flags, without waiting
    /// for their flags.
    ///
    /// - Returns: Whether the SDK was reset to a new anonymous person on the way, which drops
    ///   every flag it held.
    private func switchPerson(of sdk: PostHogSDK, to distinctId: String?, personProperties: [String: FlagValue]) -> Bool {
        // The SDK doesn't say whether it has identified someone; once it has, its distinct ID is no
        // longer its anonymous one.
        let current = sdk.getDistinctId()
        let isIdentified = current != sdk.getAnonymousId()
        // The SDK ignores an identify while someone else is identified: switching person means
        // resetting to a new anonymous one first, as PostHog's docs say for a log-out.
        let resets = isIdentified && distinctId != current
        if resets {
            sdk.reset()
        }
        // Set before identifying, so the load identify starts carries them. Reset first: the SDK
        // merges each set into the last.
        sdk.resetPersonPropertiesForFlags(reloadFeatureFlags: false)
        sdk.setPersonPropertiesForFlags(personProperties.mapValues(\.jsonObject), reloadFeatureFlags: false)
        if let distinctId, distinctId != sdk.getDistinctId() {
            sdk.identify(distinctId)
        }
        return resets
    }

    /// Records how a load through `setup` ended in ``status``, and sends every key held before or
    /// after it when the load followed a reset or the vendor started or stopped answering.
    ///
    /// - Parameters:
    ///   - loadFailed: Whether the SDK said the load failed.
    ///   - heldBefore: The keys the SDK held before it was reset to a new person for this load, or
    ///     `nil` when it wasn't reset.
    ///   - setup: The instance that loaded, and its route.
    /// - Throws: Why the load failed, when it did.
    private func record(loadFailed: Bool, resetFrom heldBefore: Set<String>?, in setup: Setup) throws(PostHogVendor.Failure) {
        let sdk = setup.sdk
        let route = setup.route
        // The SDK says only that the load failed; its `/flags` request says why.
        let failure = loadFailed ? PostHogVendor.Failure(route.latestExchange) : nil
        let status: PostHogVendor.Status = if let failure {
            if sdk.getAllFeatureFlags() != nil { .stale(failure) } else { .failed(failure) }
        } else {
            .ready
        }
        let previous = currentStatus.withLock { current in
            defer { current = status }
            return current
        }
        // The listener sends only each load's diff, which misses a consumer that re-resolved at
        // the wrong moment. It may have sent this load's keys while resolving still threw (an
        // identify's own load lands before the reload this waits for, whose diff is then empty),
        // so the consumer got its default. And a reset leaves the SDK holding no flags until the
        // anonymous person's load lands, then the new person's: a consumer that re-resolved in
        // between got its default too, and neither diff names a key all three people agree on.
        // So after a reset, or once resolving starts or stops answering, every key held before
        // or after goes out again, after the status is set; extra keys are allowed.
        if heldBefore != nil || previous.answers != status.answers {
            for key in (heldBefore ?? []).union(PostHogFlag.all(in: sdk).keys).sorted() {
                flagChanges.send(key)
            }
        }
        if let failure {
            throw failure
        }
    }
}

// @unchecked for the reason the service is: the SDK's types are classes it never marks Sendable,
// and it guards its own state.
/// What a service makes from its configuration at its first identify.
private struct Setup: @unchecked Sendable {
    /// The service's own SDK instance.
    let sdk: PostHogSDK
    /// Where the instance's `/flags` requests go.
    let route: FlagsRoute
    /// The instance's flag listener, which sends the keys each load changes.
    let subscription: PostHogFeatureFlagsSubscription
}

extension PostHogVendor.Status {
    /// Whether the vendor answers from the SDK's flags, rather than throwing `VendorError`.
    fileprivate var answers: Bool {
        switch self {
        case .notLoaded, .failed: false
        case .ready, .stale: true
        }
    }
}

extension PostHogVendor.Failure {
    /// Why a load whose latest `/flags` request came to `exchange` failed.
    fileprivate init(_ exchange: FlagsExchange?) {
        switch exchange {
        case .responded(let statusCode):
            switch statusCode {
            // The SDK failed a load that got a success: it couldn't read the body as flags.
            case 200 ..< 300: self = .malformedResponse
            case 400: self = .invalidContext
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

extension FlagValue {
    /// The value as the SDK takes a property: a JSON object, as JSONSerialization would read it.
    fileprivate var jsonObject: Any {
        switch self {
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        case .list(let values): values.map(\.jsonObject)
        case .structure(let values): values.mapValues(\.jsonObject)
        case .null: NSNull()
        }
    }
}

extension Container {
    // Unique, a service for each vendor: each makes its own SDK instance and closes it when its
    // vendor is released.
    /// The PostHog SDK as a ``PostHogVendor`` reads it, one instance for each vendor.
    ///
    /// A vendor resolves it once, when it is made, and hands it its configuration with each start;
    /// the first start makes the SDK's instance from it. A test that makes a vendor inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered. Register a
    /// mock:
    ///
    /// ```swift
    /// Container.postHogService.register { service }
    /// ```
    ///
    /// or opt into the SDK with `Container.postHogService.useProduction()`, and register
    /// `Container.postHogTransport` to answer its `/flags` requests.
    public static let postHogService = Factory {
        _PostHogService() as any PostHogService
    }
}
#endif
