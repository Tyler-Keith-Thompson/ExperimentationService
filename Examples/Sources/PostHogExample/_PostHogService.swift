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
final class _PostHogService: PostHogService, @unchecked Sendable {
    private let sdk: PostHogSDK
    private let route: FlagsRoute
    private let currentStatus = Mutex<PostHogVendor.Status>(.notLoaded)
    private let flagChanges = PassthroughSubject<String>()
    // AFLU-90: a send that resumes a consumer while that consumer's task is being cancelled can
    // deadlock in Afluent's SubjectBroadcaster, and every cancelled FlagClient.values consumer is
    // one: swift-async-algorithms' merge cancels the child waiting in this subject's next(). The SDK
    // calls its flag listeners on the main thread, so every send hops to this serial queue, which
    // keeps the main thread out of that deadlock and the keys in order. The queue's thread, from
    // Dispatch's pool, can still stall until the Afluent fix ships.
    private let sends = DispatchQueue(label: "PostHogExample._PostHogService.sends")
    private let subscription: PostHogFeatureFlagsSubscription
    // Switching person is a check-then-act across an await (who is the SDK's person now?), so
    // identifies run one at a time; an actor would let a second start in while the first waits for
    // its flags.
    private let identifies = SerialTaskQueue()

    init(configuration: PostHogConfiguration) {
        route = FlagsRoute(projectToken: configuration.projectToken, transport: Container.postHogTransport())
        FlagsURLProtocol.register(route)
        let sdk = PostHogSDK.with(configuration.postHogConfig)
        self.sdk = sdk
        // From the flags the SDK starts with, a previous launch's cache included, so the first
        // load reports only what it changes.
        let snapshot = FlagSnapshot(PostHogFlag.all(in: sdk))
        let flagChanges = flagChanges
        let sends = sends
        // Weak: the SDK holds its listeners, so a strong reference would keep it alive.
        subscription = sdk.onFeatureFlags { [weak sdk] _ in
            guard let sdk else { return }
            let changed = snapshot.replace(with: PostHogFlag.all(in: sdk))
            sends.async {
                for key in changed {
                    // AFLU-90: see `sends`.
                    flagChanges.send(key)
                }
            }
        }
    }

    // `changes` ends here, when the vendor holding the service is released, rather than leaving
    // listeners suspended until their tasks are cancelled. An identify in flight holds the service,
    // so this runs only once none is.
    deinit {
        subscription.unsubscribe()
        // The route goes first, so a request the close starts, or one still in flight, finds no
        // route and fails as cancelled rather than running its transport in a container that may
        // already be finished.
        FlagsURLProtocol.unregister(route)
        // The instance is this service's own, so closing it touches no one else's.
        sdk.close()
        // The subject, not `self`, which is going; queued after any keys still to send.
        let flagChanges = flagChanges
        sends.async {
            // AFLU-90: see `sends`.
            flagChanges.send(completion: .finished)
        }
    }

    var status: PostHogVendor.Status {
        currentStatus.withLock { $0 }
    }

    var changes: AnyAsyncSequence<String> {
        flagChanges.eraseToAnyAsyncSequence()
    }

    func value(forKey key: String) -> FlagValue? {
        sdk.getFeatureFlagResult(key)?.flagValue
    }

    func payload(forKey key: String) -> FlagValue? {
        // A payload isn't exposure, so reading one captures no `$feature_flag_called`.
        sdk.getFeatureFlagResult(key, sendFeatureFlagEvent: false)?.payloadValue
    }

    // The work and the queued job hold the service strongly, so it outlives an identify in flight.
    // That ends: the SDK calls a reload's callback exactly once, after its request, which its
    // session times out. A cancelled caller doesn't cancel the queued job.
    func identify(distinctId: String?, personProperties: [String: FlagValue]) -> any AsynchronousUnitOfWork<Void> {
        DeferredTask { [self] in
            try await identifies.enqueue { [self] in
                switchPerson(to: distinctId, personProperties: personProperties)
                // A SingleValueSubject bridges the SDK's callback: a continuation would too, but
                // would trap should the callback ever come twice.
                let loaded = SingleValueSubject<Bool>()
                sdk.reloadFeatureFlags { result in
                    try? loaded.send(result.errorsLoading)
                }
                try record(loadFailed: try await loaded.execute())
            }
        }
        .eraseToAnyUnitOfWork()
    }

    /// Makes `distinctId` the SDK's person, with `personProperties` for flags, without waiting for
    /// their flags.
    private func switchPerson(to distinctId: String?, personProperties: [String: FlagValue]) {
        // The SDK doesn't say whether it has identified someone; once it has, its distinct ID is no
        // longer its anonymous one.
        let current = sdk.getDistinctId()
        let isIdentified = current != sdk.getAnonymousId()
        // The SDK ignores an identify while someone else is identified: switching person means
        // resetting to a new anonymous one first, as PostHog's docs say for a log-out.
        if isIdentified, distinctId != current {
            sdk.reset()
        }
        // Set before identifying, so the load identify starts carries them. Reset first: the SDK
        // merges each set into the last.
        sdk.resetPersonPropertiesForFlags(reloadFeatureFlags: false)
        sdk.setPersonPropertiesForFlags(personProperties.mapValues(\.jsonObject), reloadFeatureFlags: false)
        if let distinctId, distinctId != sdk.getDistinctId() {
            sdk.identify(distinctId)
        }
    }

    /// Records how a load ended in ``status``.
    ///
    /// - Throws: Why the load failed, when it did.
    private func record(loadFailed: Bool) throws(PostHogVendor.Failure) {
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
        // The listener may already have sent this load's keys while resolving still threw (an
        // identify's own load lands before the reload this waits for, whose diff is then empty),
        // so a consumer that re-resolved on them got its default. Once resolving answers, every
        // key the SDK holds goes out again, after the status is set; extra keys are allowed.
        if !previous.answers, status.answers {
            let keys = PostHogFlag.all(in: sdk).keys.sorted()
            let flagChanges = flagChanges
            sends.async {
                for key in keys {
                    // AFLU-90: see `sends`.
                    flagChanges.send(key)
                }
            }
        }
        if let failure {
            throw failure
        }
    }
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
    /// The PostHog SDK as a ``PostHogVendor`` reads it, one instance for each vendor, for a
    /// configuration.
    ///
    /// A vendor resolves it once, when it is made. A test that makes a vendor inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered. Register a
    /// mock:
    ///
    /// ```swift
    /// Container.postHogService.register { _ in service }
    /// ```
    ///
    /// or opt into the SDK with `Container.postHogService.useProduction()`, and register
    /// `Container.postHogTransport` to answer its `/flags` requests.
    public static let postHogService = Factory { (configuration: PostHogConfiguration) in
        _PostHogService(configuration: configuration) as any PostHogService
    }
}
#endif
