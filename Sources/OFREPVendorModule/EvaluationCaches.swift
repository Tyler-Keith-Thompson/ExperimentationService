import Clocks
import FeatureFlags

/// The evaluations an ``OFREPVendor`` keeps for contexts other than its own, each fetched when a
/// resolve first asks for it, bounded by its ``OFREPVendor/ContextCacheLimits``, and the hold a
/// server's `Retry-After` puts on every request the vendor sends.
///
/// A dictionary by context, with the least recently used found by a scan when one must go: the
/// scan costs O(*n*) only when a new context arrives at the limit, which is when a request goes out
/// anyway, so an ordered structure kept on every resolve would cost more than it saves.
struct EvaluationCaches {
    private var entries: [EvaluationContext: Entry] = [:]
    /// The number of the latest use, so the least recently used entry is the one with the lowest.
    private var uses: UInt64 = 0
    let limits: OFREPVendor.ContextCacheLimits
    // Here rather than in each context's cache: a server that limits requests limits the vendor's
    // credentials, not one subject, so a 429 for one context holds back every other's too.
    /// The latest wait a server asked for, for any context, or `nil` before one.
    private(set) var hold: Hold?

    init(limits: OFREPVendor.ContextCacheLimits) {
        self.limits = limits
    }

    /// One context's evaluations, and when they were last used.
    private struct Entry {
        var cache: EvaluationCache
        var lastUse: UInt64
    }

    /// What a resolve found for a context, and the fetch its caller starts, if any.
    struct Lookup {
        var answer: Result<FlagValue?, VendorError>
        var started: Fetch?
    }

    /// The failure that asked the vendor to wait, while its wait hasn't passed at `now`.
    func failureHolding(at now: AnyClock<Duration>.Instant) -> OFREPVendor.Failure? {
        hold.flatMap { now < $0.until ? $0.failure : nil }
    }

    /// The value of `key` for `context`, after using the context at `now`.
    mutating func lookUp(_ key: String, for context: EvaluationContext, at now: AnyClock<Duration>.Instant) -> Lookup {
        let use = use(context, at: now)
        let answer = Result { () throws(VendorError) in try entries[context]?.cache.value(of: key) ?? nil }
        return Lookup(answer: answer, started: use.started)
    }

    /// Marks `context` used at `now`, adding it when it's new and dropping the least recently used
    /// idle contexts past the count limit, and starts a fetch when one is due: the context is new,
    /// or its last fetch is `maxAge` old, with none in flight and no `Retry-After` holding requests
    /// back.
    mutating func use(_ context: EvaluationContext, at now: AnyClock<Duration>.Instant) -> EvaluationCache.Use {
        uses += 1
        var entry = entries[context] ?? Entry(cache: EvaluationCache(context: context), lastUse: uses)
        entry.lastUse = uses
        let use = entry.cache.use(at: now, maxAge: limits.maxAge, notBefore: hold?.until)
        entries[context] = entry
        dropLeastRecentlyUsed(keeping: context)
        return use
    }

    /// Takes `outcome` as the answer to `fetch`, ends the fetch, and gives the keys whose values it
    /// changed, sorted, or the outcome's failure.
    mutating func finish(_ fetch: Fetch, with outcome: Outcome) -> Result<[String], OFREPVendor.Failure> {
        holdRequests(after: outcome, of: fetch.attempt)
        // An entry whose fetch is in flight is never dropped, so the fetch's entry is still here.
        guard var entry = entries[fetch.attempt.context] else {
            return .success([])
        }
        defer { entries[fetch.attempt.context] = entry }
        entry.cache.endFetch()
        return Result { () throws(OFREPVendor.Failure) in try entry.cache.record(outcome, of: fetch.attempt) }
    }

    /// Holds requests back as long as `outcome`'s `Retry-After` asks, counted from when `attempt`
    /// was sent, unless an earlier answer already holds them back longer.
    mutating func holdRequests(after outcome: Outcome, of attempt: Attempt) {
        guard case .failed(let failure, let retryAfter?) = outcome else {
            return
        }
        let until = attempt.sentAt.advanced(by: retryAfter)
        if hold.map({ until > $0.until }) ?? true {
            hold = Hold(until: until, failure: failure)
        }
    }

    // An entry whose fetch is in flight stays, past the limit if every entry is fetching: dropping
    // it would leave its waiters without the values they waited for, and its next resolve would
    // send the same request again.
    private mutating func dropLeastRecentlyUsed(keeping used: EvaluationContext) {
        while entries.count > limits.countLimit {
            let idle = entries.lazy.filter { $0.key != used && $0.value.cache.inFlight == nil }
            guard let leastRecentlyUsed = idle.min(by: { $0.value.lastUse < $1.value.lastUse })?.key else {
                return
            }
            entries[leastRecentlyUsed] = nil
        }
    }
}
