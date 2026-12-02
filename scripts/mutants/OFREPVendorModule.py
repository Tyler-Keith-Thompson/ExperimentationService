# Planted bugs for OFREPVendorModule; run with `just mutate OFREPVendorModule`. See scripts/mutate.py.
#
# Each mutant is Mutant(name, file, old, new), where `old` occurs once in
# Sources/OFREPVendorModule/<file> (or `nth=` picks one), and mode="stmt" replaces whole
# statements rather than an expression. Every mutant must be caught; one that survives needs a
# test, or a note here saying why it is equivalent to the original.
#
# Known equivalent mutants (they survive by design): none. Left unplanted as equivalent under any
# test: `container.contains(.value)` (an entry without a value fails to decode one either way).

TESTS = ["OFREPVendorModuleTests"]

V = "OFREPVendor.swift"
C = "EvaluationCache.swift"
O = "Outcome.swift"
A = "Attempt.swift"
Q = "BulkEvaluationRequest.swift"
R = "BulkEvaluationResponse.swift"
E = "EvaluationCaches.swift"
L = "OFREPVendor+ContextCacheLimits.swift"
F = "Fetch.swift"
RC = "OFREPVendor+RESTServiceConfiguration.swift"

MUTANTS = [
    # Making the vendor
    Mutant("endpointpath", V, '"ofrep/v1/evaluate/flags"', '"ofrep/v1/evaluate"'),
    Mutant("headersnotkept", V, "self.headerFields = headerFields", "self.headerFields = [:]", mode="stmt"),
    Mutant("headersnotadded", A, "request.headerFields.append(contentsOf: headerFields)", "_ = headerFields", mode="stmt"),
    # nth=0 is a fetch for another context's (start), nth=1 one for the vendor's own (startOwn).
    Mutant("otherfetchdropsheaders", V,
           "Self.outcome(of: fetch.attempt, through: restService, to: endpoint, carrying: headerFields)",
           "Self.outcome(of: fetch.attempt, through: restService, to: endpoint, carrying: [:])", nth=0),
    Mutant("ownfetchdropsheaders", V,
           "Self.outcome(of: fetch.attempt, through: restService, to: endpoint, carrying: headerFields)",
           "Self.outcome(of: fetch.attempt, through: restService, to: endpoint, carrying: [:])", nth=1),
    Mutant("refreshdropsheaders", V, "Self.exchange(attempt, through: restService, to: endpoint, carrying: headerFields)",
           "Self.exchange(attempt, through: restService, to: endpoint, carrying: [:])"),
    Mutant("transportignoressession", RC, "RESTServiceConfiguration(session: Container.ofrepVendorSession())",
           "RESTServiceConfiguration(session: .shared)"),
    Mutant("namedropped", V, "self.name = name", 'self.name = "OFREPVendor"', mode="stmt"),
    Mutant("changesheardnowhere", V, "changedKeys.eraseToAnyAsyncSequence()",
           "PassthroughSubject<String>().eraseToAnyAsyncSequence()"),
    # Refreshing
    Mutant("contextignored", V, "refresh(changingContextTo: context)", "refresh(changingContextTo: nil)"),
    # nth=0 of `changedKeys.send(key)` is a fetch for another context's (recordOther), nth=1 a
    # refresh's (record).
    Mutant("otherreportsnothing", V, "changedKeys.send(key)", "_ = key", mode="stmt", nth=0),
    Mutant("reportsnothing", V, "changedKeys.send(key)", "_ = key", mode="stmt", nth=1),
    # Polling
    Mutant("nonpositiveaccepted", V, "interval > .zero", "true"),
    # shorterwait comes first, so the two after it pick the original inside its schema (nth=1).
    Mutant("shorterwait", V, "max(start.advanced(by: interval), otherContexts.withLock { $0.hold?.until } ?? start)",
           "min(start.advanced(by: interval), otherContexts.withLock { $0.hold?.until } ?? start)"),
    Mutant("ignoresinterval", V, "start.advanced(by: interval)", "start", nth=1),
    Mutant("ignoresretryafter", V, "otherContexts.withLock { $0.hold?.until } ?? start", "start", nth=1),
    # Resolving
    # `throw .failed` is the failed state's (nth=0), then a flag the server answered with an error
    # (nth=1); failedisnotready's schema adds a `throw .notReady` after the not-loaded one.
    Mutant("failedanswersnil", C, "throw .failed", "return nil", mode="stmt", nth=0),
    Mutant("failedisnotready", C, "throw .failed", "throw .notReady", mode="stmt", nth=0),
    Mutant("flagerroranswersnil", C, "throw .failed", "return nil", mode="stmt", nth=1),
    Mutant("notloadedanswersnil", C, "throw .notReady", "return nil", mode="stmt", nth=0),
    Mutant("notloadedisfailed", C, "throw .notReady", "throw .failed", mode="stmt", nth=0),
    # Beginning a request
    Mutant("contextalwayschanges", C, "newContext != context", "true"),
    Mutant("keepsoldcontext", C, "context = newContext", "_ = newContext", mode="stmt"),
    Mutant("keepsinflight", C, "appliedThrough = newestRequest", "_ = newestRequest", mode="stmt"),
    Mutant("keepsetagonchange", C, "snapshot.eTag = nil", "_ = snapshot", mode="stmt", nth=0),
    Mutant("numberstuck", C, "newestRequest += 1", "_ = newestRequest", mode="stmt"),
    Mutant("sendsnoetag", C, "state.snapshot?.eTag", "EntityTag?.none"),
    # Recording an outcome
    Mutant("lateapplied", C, "attempt.number > appliedThrough", "true"),
    Mutant("appliedthroughstuck", C, "appliedThrough = attempt.number", "_ = attempt.number", mode="stmt"),
    Mutant("droppedfailuresilent", C, "throw failure", "return []", mode="stmt", nth=0),
    Mutant("diffreportsnothing", C, "previous.keysDiffering(from: evaluations)", "[String]()"),
    Mutant("notmodifiedwithoutetag", C, "attempt.eTag != nil", "true"),
    Mutant("staleasfailed", C, "state.snapshot.map { .stale($0, failure) } ?? .failed(failure)", "State.failed(failure)"),
    Mutant("reportsunchanged", C, "self[$0] != other[$0]", "true"),
    Mutant("missesremoved", C, "Set(keys).union(other.keys)", "Set(other.keys)"),
    Mutant("missesadded", C, "Set(keys).union(other.keys)", "Set(keys)"),
    Mutant("reportsdescending", C, "differing.sorted()", "differing.sorted(by: >)"),
    # What a response comes to
    Mutant("notmodifiedfails", O, "self = .notModified", "self = .failed(.unexpectedStatus, retryAfter: nil)", mode="stmt"),
    Mutant("etagignored", O, "try? response.headerFields.value(EntityTag.self)", "EntityTag?.none"),
    Mutant("badrequestunexpected", O, "self = .failed(.invalidContext, retryAfter: nil)",
           "self = .failed(.unexpectedStatus, retryAfter: nil)", mode="stmt"),
    Mutant("unauthorizedunexpected", O, "self = .failed(.unauthorized, retryAfter: nil)",
           "self = .failed(.unexpectedStatus, retryAfter: nil)", mode="stmt"),
    Mutant("ratelimitedunexpected", O, ".failed(.rateLimited, retryAfter: Self.wait(requestedBy: clientError.response))",
           ".failed(.unexpectedStatus, retryAfter: nil)"),
    Mutant("ratelimitnowait", O, "Self.wait(requestedBy: clientError.response)", "Duration?.none"),
    Mutant("serverunexpected", O, ".failed(.serverError, retryAfter: Self.wait(requestedBy: serverError.response))",
           ".failed(.unexpectedStatus, retryAfter: nil)"),
    Mutant("servernowait", O, "Self.wait(requestedBy: serverError.response)", "Duration?.none"),
    Mutant("failurebecomesunreachable", O, "self = .failed(failure, retryAfter: nil)",
           "self = .failed(.unreachable, retryAfter: nil)", mode="stmt"),
    Mutant("waitzero", O, "retryAfter.delay(after: serverDate ?? receivedAt)", "Duration.zero"),
    # A Retry-After date measured against the local clock though the response has a Date field;
    # the Date field read when there is none; and a Date field that doesn't parse taken as one
    # from long ago rather than replaced with the local clock.
    Mutant("retryafterignoresdate", O, "serverDate ?? receivedAt", "receivedAt"),
    Mutant("retryafternolocalclock", O, "serverDate ?? receivedAt", "serverDate ?? Date.distantPast"),
    Mutant("malformeddatenotlocal", O,
           "(try? response.headerFields.value(OriginationDate.self, context: receivedAt))?.date",
           "(try? response.headerFields.value(OriginationDate.self, context: receivedAt))?.date"
           " ?? (response.headerFields[.date] == nil ? nil : Date.distantPast)"),
    # The request
    Mutant("nocontenttype", A, 'request.headerFields[.contentType] = "application/json"', "_ = 0", mode="stmt"),
    Mutant("noaccept", A, 'request.headerFields[.accept] = "application/json"', "_ = 0", mode="stmt"),
    Mutant("noifnonematch", A, "request.headerFields.setValue(IfNoneMatch.entityTags([eTag]))", "_ = eTag", mode="stmt"),
    Mutant("notargetingkey", Q, 'fields["targetingKey"] = .string(targetingKey)', "_ = targetingKey", mode="stmt"),
    Mutant("unencodablesent", Q, "throw .invalidContext", "return Data()", mode="stmt"),
    # The response
    Mutant("firstduplicatewins", R, "{ _, last in last }", "{ first, _ in first }"),
    Mutant("notfoundfails", R, 'errorCode == "FLAG_NOT_FOUND" ? nil : .failed', "Evaluation.failed"),
    Mutant("emptyerrorcodefails", R, "!errorCode.isEmpty", "true"),
    Mutant("malformedaccepted", R, "throw .malformedResponse", "throw .unexpectedStatus", mode="stmt"),
    Mutant("changesneverend", V, "changedKeys.send(completion: .finished)", "_ = changedKeys", mode="stmt"),
    # Contexts other than the vendor's own, and the vendor's own as prepare(for:) fetches it.
    # Unplanted: waiting with the subject's `execute()` rather than `toAsyncSequence()`, which
    # differs only when a cancelled waiter and a later one overlap a fetch, which no deterministic
    # test arranges; the outcome a cancelled exchange gives, as nothing cancels the tasks that run
    # one; and the guard for a finished fetch's missing entry, which no entry in flight can be.
    Mutant("limitsdropped", V, "EvaluationCaches(limits: contextCacheLimits)", "EvaluationCaches(limits: .default)"),
    Mutant("emptynotown", V, "context == EvaluationContext() || context == self.context", "context == self.context"),
    Mutant("ownnotown", V, "context == EvaluationContext() || context == self.context", "context == EvaluationContext()"),
    Mutant("everycontextown", V, "context == EvaluationContext() || context == self.context", "true"),
    # `start(fetch)` is the resolve's (nth=0), then the prepare's (nth=1).
    Mutant("resolveneverfetches", V, "start(fetch)", "_ = fetch", mode="stmt", nth=0),
    Mutant("preparenofetch", V, "start(fetch)", "_ = fetch", mode="stmt", nth=1),
    Mutant("prepareownnofetch", V, "startOwn(fetch)", "_ = fetch", mode="stmt"),
    Mutant("prepareownneverages", V, "$0.limits.maxAge", "Duration.seconds(1_000_000)"),
    # `$0.hold?.until` is the own prepare's (nth=0); polling's sits inside shorterwait's schema.
    Mutant("prepareownignoreshold", V, "$0.hold?.until", "AnyClock<Duration>.Instant?.none", nth=0),
    Mutant("prepareneverwaits", V, "!use.hasFetched", "false"),
    Mutant("preparealwayswaits", V, "!use.hasFetched", "true"),
    # `try? fetch.done.send()` is another context's fetch's (nth=0), then the own one's (nth=1).
    Mutant("otherdonenotsent", V, "try? fetch.done.send()", "_ = fetch", mode="stmt", nth=0),
    Mutant("owndonenotsent", V, "try? fetch.done.send()", "_ = fetch", mode="stmt", nth=1),
    Mutant("ownfetchnotrecorded", V, "try? record(Exchange(attempt: fetch.attempt, outcome: outcome))", "_ = outcome", mode="stmt"),
    Mutant("ownfetchneverends", V, "cache.withLock { $0.endFetch() }", "_ = fetch", mode="stmt"),
    Mutant("refreshignoreshold", V, "otherContexts.withLock({ $0.failureHolding(at: now) })", "OFREPVendor.Failure?.none"),
    Mutant("ownretryafternotheld", V, "otherContexts.withLock { $0.holdRequests(after: exchange.outcome, of: exchange.attempt) }",
           "_ = exchange", mode="stmt"),
    Mutant("preparenowait", F, "_ = try? await waiting.next()", "_ = waiting", mode="stmt"),
    # One context's fetches
    Mutant("neveraged", C, "now >= $0.advanced(by: maxAge)", "false"),
    Mutant("alwaysaged", C, "now >= $0.advanced(by: maxAge)", "true"),
    Mutant("agedlate", C, "now >= $0.advanced(by: maxAge)", "now > $0.advanced(by: maxAge)"),
    Mutant("holdignored", C, "notBefore.map { now < $0 } ?? false", "false"),
    Mutant("heldpastwait", C, "now < $0", "now <= $0"),
    Mutant("fetchwhilefetching", C, "inFlight == nil", "true"),
    Mutant("fetchingnotmarked", C, "inFlight = started", "_ = started", mode="stmt"),
    Mutant("alwaysfetched", C, "fetchedAt != nil", "true"),
    Mutant("neverfetched", C, "fetchedAt != nil", "false"),
    Mutant("fetchtimenotkept", C, "fetchedAt = attempt.sentAt", "_ = attempt", mode="stmt"),
    Mutant("endfetchkeepsinflight", C, "inFlight = nil", "_ = inFlight", mode="stmt"),
    # The evaluations kept for other contexts
    Mutant("lookupanswersnil", E, "entries[context]?.cache.value(of: key) ?? nil", "nil"),
    Mutant("usenotrecorded", E, "entry.lastUse = uses", "_ = uses", mode="stmt"),
    Mutant("otherholdignored", E, "hold?.until", "AnyClock<Duration>.Instant?.none"),
    Mutant("neverdrops", E, "entries.count > limits.countLimit", "false"),
    Mutant("dropsatlimit", E, "entries.count > limits.countLimit", "entries.count >= limits.countLimit"),
    Mutant("dropsinflight", E, "$0.value.cache.inFlight == nil", "true"),
    Mutant("dropsjustused", E, "$0.key != used", "true"),
    Mutant("dropsmostrecent", E, "$0.value.lastUse < $1.value.lastUse", "$0.value.lastUse > $1.value.lastUse"),
    Mutant("otherfetchneverends", E, "entry.cache.endFetch()", "_ = entry", mode="stmt"),
    Mutant("otherretryafternotheld", E, "holdRequests(after: outcome, of: fetch.attempt)", "_ = outcome", mode="stmt"),
    # The Retry-After hold
    # Each mutant whose original holds another's comes first, so the inner one finds its original
    # once, inside the outer one's schema.
    Mutant("holdnotkept", E, "hold = Hold(until: until, failure: failure)", "_ = until", mode="stmt"),
    Mutant("holdnevertaken", E, "hold.map({ until > $0.until }) ?? true", "false"),
    Mutant("holdshortened", E, "until > $0.until", "true"),
    Mutant("holdneverpasses", E, "now < $0.until ? $0.failure : nil", "$0.failure"),
    Mutant("heldatwaitsend", E, "now < $0.until", "now <= $0.until"),
    # ContextCacheLimits
    Mutant("countlimitunchecked", L, "countLimit > 0", "true"),
    Mutant("maxageunchecked", L, "maxAge > .zero", "true"),
    Mutant("countlimitdropped", L, "countLimit = validCountLimit", "countLimit = 1", mode="stmt"),
    Mutant("maxagedropped", L, "self.maxAge = maxAge", "self.maxAge = .seconds(1)", mode="stmt"),
    Mutant("defaultcountwrong", L, "1_000", "1"),
    Mutant("defaultagewrong", L, ".seconds(60)", ".seconds(1)"),
]
