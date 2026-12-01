import Afluent
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
import HTTPTypes
import Logging
import RESTService
import RESTServiceURLSession
import Synchronization

// A class, as JSONVendor is: every holder of the vendor sees one cache and its refreshes. The
// cache sits behind a Mutex because `resolve` is synchronous, so an actor's hops would make it
// async; switch to an actor if resolving ever has to await. Changed keys go out through a
// PassthroughSubject, which fans each out to every listener subscribed at the time.
//
// Refreshes aren't shared between simultaneous callers (`shareFromCache`): sharing would let one
// caller's cancellation fail the others', and numbered requests already keep a late answer from
// overwriting a newer one, so two refreshes at once cost a request and nothing else.

/// A vendor that evaluates flags through the OpenFeature Remote Evaluation Protocol (OFREP), so
/// one adapter reaches flagd, GO Feature Flag and any other server that speaks it.
///
/// The vendor evaluates every flag for one context at a time, with OFREP's bulk evaluation
/// (`POST /ofrep/v1/evaluate/flags`), and answers from what the last successful request gave, as
/// OFREP's static-context clients do. So `resolve` reads the cache and ignores the context it's
/// given; ``refresh(for:)`` changes the context.
///
/// ```swift
/// let vendor = OFREPVendor(
///     baseURL: configuration.flagsServer,
///     context: EvaluationContext(targetingKey: user.id),
///     headerFields: [.authorization: "Bearer \(apiKey)"]
/// )
/// let client = FlagClient(vendor: vendor)
/// let polling = Task { try await vendor.run(pollingEvery: .seconds(60)) }
/// ```
///
/// Each refresh sends the entity tag of the evaluations it holds as `If-None-Match`, and a `304
/// Not Modified` keeps them. The keys whose values a refresh adds, changes or removes go out
/// through ``changes``.
///
/// Until a refresh finishes, resolving throws `VendorError.notReady`, and after failures with
/// nothing cached it throws `VendorError.failed`, so a `FlagClient` gives a flag its default value.
/// After a failure with values cached, the vendor keeps answering with them, and ``status`` says
/// why they are stale.
///
/// The vendor sends requests through the `RESTService` client `Container.RESTService` gives for
/// `baseURL`, `headerFields` and the transport `Container.RESTServiceURLSessionTransport` gives
/// for `Container.ofrepVendorSession`, and polls on `Container.ofrepVendorClock`, all resolved
/// when it is made. It never logs the context.
public final class OFREPVendor: Vendor {
    private static let logger = Logger(label: "OFREPVendorModule.OFREPVendor")

    @ConstructorInjected(Container.ofrepVendorClock) private var clock: AnyClock<Duration>
    // Resolved in init rather than with a macro, as RESTService's guide has a client whose
    // configuration differs per instance do: a macro's argument can't read init's parameters.
    private let restService: any RESTService
    private let endpoint: URL
    private let cache: Mutex<EvaluationCache>
    private let changedKeys = PassthroughSubject<String>()

    /// The name evaluations give as the source of the vendor's answers.
    public let name: String

    // A released vendor's values never change again, so its `changes` ends rather than leaving
    // listeners suspended until their tasks are cancelled.
    deinit {
        changedKeys.send(completion: .finished)
    }

    /// The context the vendor evaluates flags for.
    public var context: EvaluationContext {
        cache.withLock { $0.context }
    }

    /// Where the vendor's values stand after its latest refresh.
    public var status: Status {
        cache.withLock { $0.state.status }
    }

    /// The key of each flag whose value a refresh adds, changes or removes, from when an iterator
    /// is made.
    public var changes: AnyAsyncSequence<String> {
        changedKeys.eraseToAnyAsyncSequence()
    }

    /// A vendor that evaluates flags for `context` with the OFREP server at `baseURL`.
    ///
    /// It holds no values until a refresh succeeds: run ``refresh()`` or ``run(pollingEvery:)``.
    ///
    /// - Parameters:
    ///   - baseURL: The server's address, under which OFREP's paths sit: requests go to
    ///     `<baseURL>/ofrep/v1/evaluate/flags`.
    ///   - context: Who and what flags are evaluated for.
    ///   - headerFields: Header fields every request to `baseURL`'s origin carries, such as
    ///     `Authorization` or an API key's field.
    ///   - name: The name evaluations give as the source of the vendor's answers.
    public init(
        baseURL: URL,
        context: EvaluationContext = EvaluationContext(),
        headerFields: HTTPFields = [:],
        name: String = "OFREPVendor"
    ) {
        // An absolute URL, as RESTService resolves a relative one by RFC 3986, which drops a base
        // path's last segment unless it ends in a slash.
        endpoint = baseURL.appending(path: "ofrep/v1/evaluate/flags")
        restService = Container.RESTService(
            RESTServiceConfiguration(
                baseURL: baseURL,
                headerFields: headerFields,
                transport: Container.RESTServiceURLSessionTransport(Container.ofrepVendorSession())
            )
        )
        cache = Mutex(EvaluationCache(context: context))
        self.name = name
    }

    /// The value the server gave `key` in the last successful refresh, or `nil` when it doesn't
    /// know the flag.
    ///
    /// The vendor evaluates for its own ``context``, so `context` is ignored.
    ///
    /// - Throws: `VendorError.notReady` before any refresh has finished, and `VendorError.failed`
    ///   when refreshes have failed with none succeeding, or the server answered the flag with an
    ///   error, such as `TYPE_MISMATCH` or `TARGETING_KEY_MISSING`.
    /// - Complexity: O(1) on average.
    public func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue? {
        try cache.withLock { cache throws(VendorError) in try cache.value(of: key) }
    }

    /// A unit of work that asks the server for every flag's value for the vendor's ``context``,
    /// and takes the answer.
    ///
    /// Nothing is sent until the work runs, and each run sends again. A changed answer reports
    /// its changed keys through ``changes``, sorted; a 304 or an identical answer reports none.
    /// An answer that arrives after a newer one, or after the context changed, is dropped.
    ///
    /// - Returns: The work. It throws ``Failure`` when the server's answer gives no evaluations,
    ///   which ``status`` reports too, and `CancellationError` when it is cancelled, which changes
    ///   nothing.
    public func refresh() -> some AsynchronousUnitOfWork<Void> {
        refresh(changingContextTo: nil)
    }

    /// A unit of work that switches the vendor to `context`, then refreshes its values.
    ///
    /// The vendor keeps answering with the previous context's values until the server answers
    /// for the new one; if it fails, ``status`` reports them stale. Nothing changes until the work
    /// runs.
    ///
    /// - Parameter context: Who and what flags are evaluated for from now on.
    /// - Returns: The work, which throws as ``refresh()``'s does.
    public func refresh(for context: EvaluationContext) -> some AsynchronousUnitOfWork<Void> {
        refresh(changingContextTo: context)
    }

    /// Refreshes the values at once, then every `interval`, until the task running it is
    /// cancelled.
    ///
    /// Each refresh starts `interval` after the previous one started. After a 429 or a 5xx with a
    /// `Retry-After`, the next waits at least as long as it asks, counted from when that request
    /// was sent. A refresh's failure is reported through ``status`` and
    /// doesn't end polling.
    ///
    /// - Parameter interval: How long from one refresh's start to the next's.
    /// - Throws: ``NonPositivePollInterval`` when `interval` is zero or less, before refreshing.
    public func run(pollingEvery interval: Duration = .seconds(60)) async throws(NonPositivePollInterval) {
        guard interval > .zero else {
            throw NonPositivePollInterval()
        }
        // A loop on the clock rather than Afluent's TimerSequence, whose ticks are evenly spaced:
        // each wait here depends on the last response's Retry-After.
        let clock = clock
        while !Task.isCancelled {
            let start = clock.now
            _ = try? await refresh().execute()
            let next = max(start.advanced(by: interval), cache.withLock { $0.notBefore } ?? start)
            do {
                try await clock.sleep(until: next)
            } catch {
                return
            }
        }
    }

    private func refresh(changingContextTo newContext: EvaluationContext?) -> some AsynchronousUnitOfWork<Void> {
        let restService = restService
        let clock = clock
        let endpoint = endpoint
        return DeferredTask { [self] in
            cache.withLock { $0.begin(changingContextTo: newContext, at: clock.now) }
        }
        .flatMap { attempt in
            Self.exchange(attempt, through: restService, to: endpoint)
        }
        .tryMap { [self] exchange in
            try record(exchange)
        }
    }

    /// Sends `attempt` and gives what it came to.
    private static func exchange(
        _ attempt: Attempt,
        through restService: any RESTService,
        to endpoint: URL
    ) -> some AsynchronousUnitOfWork<Exchange> {
        DeferredTask { try BulkEvaluationRequest(context: attempt.context).encoded() }
            .flatMap { body in
                restService.post(endpoint, body: body) { attempt.prepared($0) }.eraseToAnyUnitOfWork()
            }
            .map { Outcome(data: $0.data, response: $0.response) }
            .catch { error in DeferredTask { Outcome(error) } }
            .map { Exchange(attempt: attempt, outcome: $0) }
    }

    private func record(_ exchange: Exchange) throws(Failure) {
        let changed: [String]
        do {
            changed = try cache.withLock { cache throws(Failure) in try cache.record(exchange.outcome, of: exchange.attempt) }
        } catch {
            Self.log(error, status: status)
            throw error
        }
        Self.logger.debug("Refreshed flag evaluations", metadata: ["changed": "\(changed.count)"])
        for key in changed {
            changedKeys.send(key)
        }
    }

    private static func log(_ failure: Failure, status: Status) {
        if case .stale = status {
            logger.notice("Refresh failed; serving the last evaluations", metadata: ["failure": "\(failure)"])
        } else {
            logger.error("Refresh failed with no evaluations to serve", metadata: ["failure": "\(failure)"])
        }
    }
}

/// A request and what it came to.
private struct Exchange: Sendable {
    var attempt: Attempt
    var outcome: Outcome
}
