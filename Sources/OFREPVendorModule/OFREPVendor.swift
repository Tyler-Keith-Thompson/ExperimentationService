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
// overwriting a newer one, so two refreshes at once cost a request and nothing else. A fetch that
// `prepare(for:)` or a resolve starts is shared, as a server sends many requests for one context at
// once: whether to start one or join the one in flight is decided under the Mutex that holds the
// context's evaluations, and the fetch runs in a task of its own that no caller cancels, so a
// waiter's cancellation ends its own wait alone (Fetch.swift).
//
// Other contexts are fetched in bulk, one request per context, rather than one flag at a time
// through OFREP's `/ofrep/v1/evaluate/flags/{key}`, which would cost a request per flag per subject.

/// A vendor that evaluates flags through the OpenFeature Remote Evaluation Protocol (OFREP), so
/// one adapter reaches flagd, GO Feature Flag and any other server that speaks it.
///
/// The vendor evaluates every flag for a context at once, with OFREP's bulk evaluation
/// (`POST /ofrep/v1/evaluate/flags`), and answers from what the last successful request gave.
/// It has a context of its own, ``context``, which it refreshes and polls as OFREP's
/// static-context clients do, and which an empty context stands for, so an app that evaluates
/// without a context gets its user's values. ``refresh(for:)`` changes it.
///
/// It answers for any other context too, as a server that evaluates for each request's subject
/// needs. The first resolve for a context throws `VendorError.notReady` and fetches that context's
/// evaluations in the background, sharing one request among everyone who asks at once, and
/// reports the keys it fetched through ``changes`` when it lands; ``prepare(for:)``, or
/// `FlagClient.prepare(for:)`, waits for it. The vendor keeps the evaluations of the contexts used
/// most recently, up to its ``ContextCacheLimits``, and fetches a context again when it is resolved
/// `maxAge` after its last fetch, answering with what it has meanwhile. Polling refreshes the
/// vendor's own context alone.
///
/// A 429 or a 5xx with a `Retry-After` holds back every request the vendor sends, for any context,
/// until that wait has passed, counted from when the refused request was sent. A `Retry-After`
/// date is measured against the response's `Date` field, the server's own clock, or against the
/// local clock when the response has no `Date` or one that doesn't parse.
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
/// Until a context's first fetch finishes, resolving for it throws `VendorError.notReady`, and
/// after failures with nothing cached it throws `VendorError.failed`, so a `FlagClient` gives a
/// flag its default value. After a failure with values cached, the vendor keeps answering with
/// them, and ``status`` says why its own context's are stale.
///
/// The vendor sends requests through the `RESTService` client `Container.RESTService` gives for
/// `Container.ofrepVendorSession`, both resolved when it is made, and adds `headerFields` to each
/// request it sends. The client sends over the transport that
/// `Container.RESTServiceURLSessionTransport` makes for that session: the maker is resolved when
/// the vendor is made, in the container current then, and called on its first request.
/// It keeps time on `Container.ofrepVendorClock`, also resolved then: the
/// polling interval, each context's `maxAge` and a `Retry-After`'s wait. It never logs the
/// context.
public final class OFREPVendor: Vendor {
    private static let logger = Logger(label: "OFREPVendorModule.OFREPVendor")

    @ConstructorInjected(Container.ofrepVendorClock) private var clock: AnyClock<Duration>
    // One configuration for every vendor, so the macro can resolve the client: the base URL and
    // header fields differ per vendor, and a macro's argument can't read init's parameters, so the
    // vendor keeps them as data and puts them on each request itself (`endpoint`, `headerFields`).
    @ConstructorInjected(Container.RESTService, OFREPVendor.restServiceConfiguration)
    private var restService: any RESTService
    private let endpoint: URL
    private let headerFields: HTTPFields
    private let cache: Mutex<EvaluationCache>
    // The other contexts' evaluations sit behind a Mutex of their own, so a resolve for one
    // context never waits on a refresh of the vendor's own. The Retry-After hold sits there too,
    // and the vendor's own context reads it in a critical section of its own: a hold that lands
    // between the read and the decision costs at most the one request a server already in flight
    // could have refused anyway.
    private let otherContexts: Mutex<EvaluationCaches>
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

    /// The key of each flag whose value a refresh or a fetch for another context adds, changes or
    /// removes, from when an iterator is made.
    public var changes: AnyAsyncSequence<String> {
        changedKeys.eraseToAnyAsyncSequence()
    }

    /// A vendor that evaluates flags for `context`, and for any other context it is asked about,
    /// with the OFREP server at `baseURL`.
    ///
    /// It holds no values for `context` until a refresh succeeds: run ``refresh()``,
    /// ``run(pollingEvery:)`` or ``prepare(for:)``.
    ///
    /// - Parameters:
    ///   - baseURL: The server's address, under which OFREP's paths sit: requests go to
    ///     `<baseURL>/ofrep/v1/evaluate/flags`.
    ///   - context: Who and what flags are evaluated for.
    ///   - headerFields: Header fields every request to `baseURL`'s origin carries, such as
    ///     `Authorization` or an API key's field.
    ///   - name: The name evaluations give as the source of the vendor's answers.
    ///   - contextCacheLimits: How many other contexts' evaluations the vendor keeps, and how long
    ///     it answers with them before fetching them again.
    public init(
        baseURL: URL,
        context: EvaluationContext = EvaluationContext(),
        headerFields: HTTPFields = [:],
        name: String = "OFREPVendor",
        contextCacheLimits: ContextCacheLimits = .default
    ) {
        // An absolute URL, as RESTService resolves a relative one by RFC 3986, which drops a base
        // path's last segment unless it ends in a slash.
        endpoint = baseURL.appending(path: "ofrep/v1/evaluate/flags")
        self.headerFields = headerFields
        cache = Mutex(EvaluationCache(context: context))
        otherContexts = Mutex(EvaluationCaches(limits: contextCacheLimits))
        self.name = name
    }

    /// The value the server gave `key` for `context` in the last successful fetch, or `nil` when
    /// it doesn't know the flag.
    ///
    /// An empty context, and one equal to the vendor's own ``context``, read the vendor's own
    /// evaluations. Any other context reads its own: the first resolve for it starts fetching
    /// them, as does one `maxAge` after its last fetch (``ContextCacheLimits``). While a server's
    /// `Retry-After` holds requests back, it starts none, and a context not fetched yet throws
    /// `VendorError.notReady` until the first resolve after the wait.
    ///
    /// - Throws: `VendorError.notReady` before the context's first fetch has finished, and
    ///   `VendorError.failed` when its fetches have failed with none succeeding, or the server
    ///   answered the flag with an error, such as `TYPE_MISMATCH` or `TARGETING_KEY_MISSING`.
    /// - Complexity: O(1) on average; O(*n*) in the contexts kept when a new one arrives at the
    ///   count limit.
    public func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue? {
        if isOwn(context) {
            return try cache.withLock { cache throws(VendorError) in try cache.value(of: key) }
        }
        let now = clock.now
        let lookup = otherContexts.withLock { $0.lookUp(key, for: context, at: now) }
        if let fetch = lookup.started {
            start(fetch)
        }
        return try lookup.answer.get()
    }

    /// Fetches `context`'s evaluations when the vendor has none yet, and returns once it has them
    /// or the fetch has failed.
    ///
    /// It waits for the fetch a resolve started, or starts one. A context fetched before, whether
    /// the fetch succeeded or failed, returns at once, starting a fetch in the background when the
    /// last one is `maxAge` old. The vendor's own context, or an empty one, is fetched the same way,
    /// counting its refreshes and polling as fetches. While a server's `Retry-After` holds requests
    /// back it returns at once, sending nothing. Everyone waiting for one context shares one
    /// request.
    ///
    /// Cancelling the task that waits returns at once; the request goes on, and its answer is
    /// kept for everyone else, as it would be had nobody waited.
    ///
    /// - Parameter context: Who and what flags are about to be evaluated for.
    public func prepare(for context: EvaluationContext) async {
        let now = clock.now
        let use: EvaluationCache.Use
        if isOwn(context) {
            let (maxAge, notBefore) = otherContexts.withLock { ($0.limits.maxAge, $0.hold?.until) }
            use = cache.withLock { $0.use(at: now, maxAge: maxAge, notBefore: notBefore) }
            if let fetch = use.started {
                startOwn(fetch)
            }
        } else {
            use = otherContexts.withLock { $0.use(context, at: now) }
            if let fetch = use.started {
                start(fetch)
            }
        }
        if !use.hasFetched, let fetch = use.inFlight {
            await fetch.waitUntilDone()
        }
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
    ///   nothing. While a server's `Retry-After` holds requests back, it throws the ``Failure``
    ///   that asked for the wait, sending nothing and changing nothing.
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
    /// It refreshes the vendor's own ``context`` alone; other contexts are fetched again when
    /// they are resolved `maxAge` after their last fetch.
    ///
    /// Each refresh starts `interval` after the previous one started. After a 429 or a 5xx with a
    /// `Retry-After`, for this context or another, the next waits at least as long as it asks,
    /// counted from when that request was sent. A refresh's failure is reported through ``status``
    /// and doesn't end polling.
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
            let next = max(start.advanced(by: interval), otherContexts.withLock { $0.hold?.until } ?? start)
            do {
                try await clock.sleep(until: next)
            } catch {
                return
            }
        }
    }

    /// Whether the vendor's own evaluations answer for `context`: an empty context stands for the
    /// vendor's own.
    private func isOwn(_ context: EvaluationContext) -> Bool {
        context == EvaluationContext() || context == self.context
    }

    // One request per context, each in a task of its own, with no cap on how many run at once: a
    // server asks for as many contexts as it serves subjects at once, and each subject's request
    // waits on its own fetch. The keys a fetch reports through `changes` carry no context, so every
    // listener resolves them again for its own; the resolves of contexts whose values didn't change
    // cost a dictionary lookup each. A cap (a pool of N fetchers taking contexts in turn) becomes
    // worth it when a burst of new subjects would exceed what the server or the process's
    // connections allow, which a 429's Retry-After already guards against for the server.
    /// Runs `fetch` for another context in a task no waiter cancels, takes its answer, reports the
    /// keys it changed, then signals its end.
    private func start(_ fetch: Fetch) {
        let restService = restService
        let endpoint = endpoint
        let headerFields = headerFields
        Task { [self] in
            let outcome = await Self.outcome(of: fetch.attempt, through: restService, to: endpoint, carrying: headerFields)
            let changed = otherContexts.withLock { $0.finish(fetch, with: outcome) }
            switch changed {
            case .success(let keys):
                for key in keys {
                    changedKeys.send(key)
                }
            case .failure(let failure):
                // Notice rather than error: one subject's failed fetch leaves the flags at their
                // defaults for that subject alone, and the context is fetched again after `maxAge`.
                Self.logger.notice("Fetch for a context failed", metadata: ["failure": "\(failure)"])
            }
            try? fetch.done.send()
        }
    }

    // As `start(_:)` does for other contexts; see the comment there.
    /// Runs `fetch` for the vendor's own context in a task no waiter cancels, takes its answer as a
    /// refresh's, then signals its end.
    private func startOwn(_ fetch: Fetch) {
        let restService = restService
        let endpoint = endpoint
        let headerFields = headerFields
        Task { [self] in
            let outcome = await Self.outcome(of: fetch.attempt, through: restService, to: endpoint, carrying: headerFields)
            try? record(Exchange(attempt: fetch.attempt, outcome: outcome))
            cache.withLock { $0.endFetch() }
            try? fetch.done.send()
        }
    }

    /// Sends `attempt` and gives what it came to.
    private static func outcome(
        of attempt: Attempt,
        through restService: any RESTService,
        to endpoint: URL,
        carrying headerFields: HTTPFields
    ) async -> Outcome {
        do {
            return try await exchange(attempt, through: restService, to: endpoint, carrying: headerFields).execute().outcome
        } catch {
            // Only a cancellation reaches here, as `exchange` catches every other error into its
            // outcome, and nothing cancels the tasks that call this.
            return Outcome(error)
        }
    }

    private func refresh(changingContextTo newContext: EvaluationContext?) -> some AsynchronousUnitOfWork<Void> {
        let restService = restService
        let clock = clock
        let endpoint = endpoint
        let headerFields = headerFields
        return DeferredTask { [self] in
            let now = clock.now
            if let failure = otherContexts.withLock({ $0.failureHolding(at: now) }) {
                Self.logger.debug("Refresh held back by a Retry-After", metadata: ["failure": "\(failure)"])
                throw failure
            }
            return cache.withLock { $0.begin(changingContextTo: newContext, at: now) }
        }
        .flatMap { attempt in
            Self.exchange(attempt, through: restService, to: endpoint, carrying: headerFields)
        }
        .tryMap { [self] exchange in
            try record(exchange)
        }
    }

    /// Sends `attempt` and gives what it came to.
    private static func exchange(
        _ attempt: Attempt,
        through restService: any RESTService,
        to endpoint: URL,
        carrying headerFields: HTTPFields
    ) -> some AsynchronousUnitOfWork<Exchange> {
        DeferredTask { try BulkEvaluationRequest(context: attempt.context).encoded() }
            .flatMap { body in
                restService.post(endpoint, body: body) { attempt.prepared($0, carrying: headerFields) }.eraseToAnyUnitOfWork()
            }
            .map { Outcome(data: $0.data, response: $0.response) }
            .catch { error in DeferredTask { Outcome(error) } }
            .map { Exchange(attempt: attempt, outcome: $0) }
    }

    private func record(_ exchange: Exchange) throws(Failure) {
        otherContexts.withLock { $0.holdRequests(after: exchange.outcome, of: exchange.attempt) }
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
