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

MUTANTS = [
    # Making the vendor
    Mutant("endpointpath", V, '"ofrep/v1/evaluate/flags"', '"ofrep/v1/evaluate"'),
    # The argument's value: the sixth "headerFields", after four in the initializer's docs and
    # signature and the argument label on the same line. A mutant replaces an expression, so it
    # can't match the label and value together.
    Mutant("configdropsheaders", V, "headerFields", "[:]", nth=5),
    Mutant("transportignoressession", V, "Container.RESTServiceURLSessionTransport(Container.ofrepVendorSession())",
           "Container.RESTServiceURLSessionTransport(.shared)"),
    Mutant("namedropped", V, "self.name = name", 'self.name = "OFREPVendor"', mode="stmt"),
    Mutant("changesheardnowhere", V, "changedKeys.eraseToAnyAsyncSequence()",
           "PassthroughSubject<String>().eraseToAnyAsyncSequence()"),
    # Refreshing
    Mutant("contextignored", V, "refresh(changingContextTo: context)", "refresh(changingContextTo: nil)"),
    Mutant("reportsnothing", V, "changedKeys.send(key)", "_ = key", mode="stmt"),
    # Polling
    Mutant("nonpositiveaccepted", V, "interval > .zero", "true"),
    # shorterwait comes first, so the two after it pick the original inside its schema (nth=1).
    Mutant("shorterwait", V, "max(start.advanced(by: interval), cache.withLock { $0.notBefore } ?? start)",
           "min(start.advanced(by: interval), cache.withLock { $0.notBefore } ?? start)"),
    Mutant("ignoresinterval", V, "start.advanced(by: interval)", "start", nth=1),
    Mutant("ignoresretryafter", V, "cache.withLock { $0.notBefore } ?? start", "start", nth=1),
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
    Mutant("retryafterdropped", C, "retryAfter.map { attempt.sentAt.advanced(by: $0) }", "nil"),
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
    Mutant("waitzero", O, "retryAfter.delay(after: receivedAt)", "Duration.zero"),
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
]
