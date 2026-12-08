// Each test is self-contained; see OFREPVendorTests.swift. Each stubs its own MockRESTService,
// which answers each context by the targeting key in the request's body. Polling and ages run on a
// TestClock the test advances.
//
// No test sleeps. A fetch a resolve starts runs in the background, so a test waits for it to land
// by awaiting the keys it reports through `changes`, from an iterator made before the resolve; a
// fetch that must still be in flight waits on a SingleValueSubject the test sends. A fetch that
// reports nothing, such as a 304, has landed once a later resolve, past `maxAge` again, starts
// the next one: AfluentTesting's wait(until:) resolves on the real clock until it does.

import Afluent
import AfluentTesting
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RESTService
import RESTServiceURLSession
import HTTPErrors
import HTTPTypes
import Mockable
import OFREPVendorModule
import Synchronization
import Testing

@Suite("OFREPVendor: the contexts it keeps", .timeLimit(.minutes(1)))
struct OFREPVendorContextCacheTests {
    @Test("Limits of one context, fetched again after the least positive age, hold what they are given")
    func smallestLimits() throws {
        let expectedCount = 1
        let expectedAge = Duration.nanoseconds(1)

        let actual = try OFREPVendor.ContextCacheLimits(countLimit: 1, maxAge: .nanoseconds(1))

        #expect(actual.countLimit == expectedCount)
        #expect(actual.maxAge == expectedAge)
    }

    @Test("A count limit of zero or less throws nonPositiveCountLimit", arguments: [0, -1, Int.min])
    func nonPositiveCountLimit(countLimit: Int) {
        #expect(throws: InvalidContextCacheLimits.nonPositiveCountLimit) {
            try OFREPVendor.ContextCacheLimits(countLimit: countLimit, maxAge: .seconds(60))
        }
    }

    @Test("A maximum age of zero or less throws nonPositiveMaxAge", arguments: [Duration.zero, .nanoseconds(-1), .seconds(-60)])
    func nonPositiveMaxAge(maxAge: Duration) {
        #expect(throws: InvalidContextCacheLimits.nonPositiveMaxAge) {
            try OFREPVendor.ContextCacheLimits(countLimit: 1_000, maxAge: maxAge)
        }
    }

    @Test("Both limits bad, the count limit's error is thrown")
    func countLimitCheckedFirst() {
        #expect(throws: InvalidContextCacheLimits.nonPositiveCountLimit) {
            try OFREPVendor.ContextCacheLimits(countLimit: 0, maxAge: .zero)
        }
    }

    @Test("The default limits keep 1,000 contexts, each fetched again after a minute")
    func defaultLimits() {
        let expectedCount = 1_000
        let expectedAge = Duration.seconds(60)

        let actual = OFREPVendor.ContextCacheLimits.default

        #expect(actual.countLimit == expectedCount)
        #expect(actual.maxAge == expectedAge)
    }

    @Test("Past the count limit, the least recently used context is dropped, and fetched again when it is next resolved")
    func leastRecentlyUsedDropped() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let second = EvaluationContext(targetingKey: "user-2")
        let third = EvaluationContext(targetingKey: "user-3")
        let fourth = EvaluationContext(targetingKey: "user-4")
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 2, maxAge: .seconds(60))
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let text = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "")
            requests.withLock { $0.append(["user-2", "user-3", "user-4"].first { text.contains($0) } ?? "") }
            return DeferredTask {
                RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
            }
        }
        let expectedRequests = ["user-2", "user-3", "user-4", "user-3"]
        let expectedKept: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, contextCacheLimits: limits)

            await sut.prepare(for: second)
            await sut.prepare(for: third)
            _ = try sut.resolve("limit", in: second)
            await sut.prepare(for: fourth)
            let kept = try sut.resolve("limit", in: second)
            var iterator = sut.changes.makeAsyncIterator()
            let dropped = Result { () throws(VendorError) in try sut.resolve("limit", in: third) }
            _ = try await iterator.next()
            return (kept: kept, dropped: dropped)
        }

        #expect(actual.kept == expectedKept)
        #expect(actual.dropped == .failure(.notReady))
        #expect(requests.withLock { $0 } == expectedRequests)
    }

    @Test("A context resolved maxAge after its fetch is fetched again, answering with what it has until that lands")
    func refetchedAfterMaxAge() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let clock = TestClock()
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 3}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expected: [FlagValue?] = [.int(2), .int(2), .int(3)]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL, contextCacheLimits: limits)
            await sut.prepare(for: context)
            var iterator = sut.changes.makeAsyncIterator()

            await clock.advance(by: .seconds(29))
            let fresh = try sut.resolve("limit", in: context)
            verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
            await clock.advance(by: .seconds(1))
            let aged = try sut.resolve("limit", in: context)
            _ = try await iterator.next()
            return [fresh, aged, try sut.resolve("limit", in: context)]
        }

        #expect(actual == expected)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(2)
    }

    @Test("A context's failed fetch with a Retry-After past maxAge isn't fetched again until that many seconds have passed")
    func retryAfterHoldsRefetch() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let clock = TestClock()
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask<RESTServiceResponse> {
                    throw try HTTPClientError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .tooManyRequests, headerFields: [.retryAfter: "120"]),
                        data: Data(),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expectedHeld: Result<FlagValue?, VendorError> = .failure(.failed)
        let expectedValue: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL, contextCacheLimits: limits)
            await sut.prepare(for: context)
            var iterator = sut.changes.makeAsyncIterator()

            await clock.advance(by: .seconds(119))
            let held = Result { () throws(VendorError) in try sut.resolve("limit", in: context) }
            verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
            await clock.advance(by: .seconds(1))
            _ = try? sut.resolve("limit", in: context)
            _ = try await iterator.next()
            return (held: held, value: try sut.resolve("limit", in: context))
        }

        #expect(actual.held == expectedHeld)
        #expect(actual.value == expectedValue)
    }

    @Test("A context whose evaluations are maxAge old is fetched again in the background when prepared, which returns at once")
    func prepareAgedContextInBackground() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let clock = TestClock()
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let release = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    try await release.execute()
                    return RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "limit", "value": 3}]}"#.utf8),
                        response: HTTPResponse(status: .ok),
                        url: url
                    )
                }
            }
        let expected: [FlagValue?] = [.int(2), .int(3)]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL, contextCacheLimits: limits)
            await sut.prepare(for: context)
            var iterator = sut.changes.makeAsyncIterator()

            await clock.advance(by: .seconds(30))
            // The refetch waits on `release`, so this returns only because it doesn't wait for it.
            await sut.prepare(for: context)
            let before = try sut.resolve("limit", in: context)
            try release.send()
            _ = try await iterator.next()
            return [before, try sut.resolve("limit", in: context)]
        }

        #expect(actual == expected)
    }

    @Test("Polling refreshes the vendor's own context alone, never another context it has fetched")
    func pollingSkipsOtherContexts() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let other = EvaluationContext(targetingKey: "user-2")
        let clock = TestClock()
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isOther = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            // The own context's value changes on each request, so each refresh reports a change.
            let ownRequests = requests.withLock { requests in
                requests.append(isOther ? "user-2" : "own")
                return requests.filter { $0 == "own" }.count
            }
            let limit = isOther ? 100 : ownRequests
            return DeferredTask {
                RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": \#(limit)}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedRequests = ["user-2", "own", "own", "own"]

        try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            await sut.prepare(for: other)
            var iterator = sut.changes.makeAsyncIterator()

            let polling = Task { try await sut.run(pollingEvery: .seconds(30)) }
            _ = try await iterator.next()
            await clock.advance(by: .seconds(31))
            _ = try await iterator.next()
            await clock.advance(by: .seconds(31))
            _ = try await iterator.next()
            polling.cancel()
            _ = await polling.result
        }

        #expect(requests.withLock { $0 } == expectedRequests)
    }

    @Test("A context whose fetch is in flight isn't dropped past the count limit, and its fetch lands for it")
    func inFlightContextKept() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let fetching = EvaluationContext(targetingKey: "user-2")
        let other = EvaluationContext(targetingKey: "user-3")
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 1, maxAge: .seconds(60))
        let requestStarted = SingleValueSubject<Void>()
        let release = SingleValueSubject<Void>()
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isFetching = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            requests.withLock { $0.append(isFetching ? "user-2" : "user-3") }
            if isFetching {
                try? requestStarted.send()
            }
            return DeferredTask {
                if isFetching {
                    try await release.execute()
                }
                return RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": \#(isFetching ? 2 : 3)}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedValue: FlagValue? = .int(2)
        let expectedRequests = ["user-2", "user-3"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, contextCacheLimits: limits)
            _ = try? sut.resolve("limit", in: fetching)
            try await requestStarted.execute()

            await sut.prepare(for: other)
            try release.send()
            await sut.prepare(for: fetching)
            return try sut.resolve("limit", in: fetching)
        }

        #expect(actual == expectedValue)
        #expect(requests.withLock { $0 } == expectedRequests)
    }

    @Test("A context fetched again after maxAge sends its own entity tag, and a 304 keeps its values and reports nothing")
    func refetchRevalidatesWithOwnEntityTag() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let endpoint = try #require(URL(string: "https://flags.example.com/ofrep/v1/evaluate/flags"))
        let context = EvaluationContext(targetingKey: "user-2")
        let clock = TestClock()
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let ownRequests = Mutex(0)
        let contextTags = Mutex<[String?]>([])
        let transport = MockRESTServiceTransport()
        given(transport).send(.any, body: .any).willProduce { request, body in
            guard (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2") else {
                // The vendor's own context: its first answer tags its values, its second adds a key.
                let own = ownRequests.withLock { requests in
                    requests += 1
                    return requests
                }
                let flags = own == 1 ? #"[{"key": "limit", "value": 1}]"# : #"[{"key": "limit", "value": 1}, {"key": "sentinel", "value": true}]"#
                return RESTServiceResponse(
                    data: Data(#"{"flags": \#(flags)}"#.utf8),
                    response: HTTPResponse(status: .ok, headerFields: [.eTag: #""own-tag""#]),
                    url: endpoint
                )
            }
            let tag = request.headerFields[.ifNoneMatch]
            contextTags.withLock { $0.append(tag) }
            guard tag == nil else {
                return RESTServiceResponse(data: Data(), response: HTTPResponse(status: .notModified), url: endpoint)
            }
            return RESTServiceResponse(
                data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8),
                response: HTTPResponse(status: .ok, headerFields: [.eTag: #""user-2-tag""#]),
                url: endpoint
            )
        }
        let expectedTags: [String?] = [nil, #""user-2-tag""#, #""user-2-tag""#]
        let expectedKey: String? = "sentinel"
        let expectedValue: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.useProduction()
            Container.RESTServiceLogger.useProduction()
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in transport } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL, contextCacheLimits: limits)
            try await sut.refresh().execute()
            await sut.prepare(for: context)
            var iterator = sut.changes.makeAsyncIterator()

            await clock.advance(by: .seconds(30))
            _ = try sut.resolve("limit", in: context)
            await clock.advance(by: .seconds(30))
            @Sendable func thirdFetchStarted() -> Bool {
                _ = try? sut.resolve("limit", in: context)
                return contextTags.withLock { $0.count } == 3
            }
            // The third fetch starts only once the 304 has landed, as a fetch in flight blocks it.
            try await wait(until: thirdFetchStarted(), timeout: .seconds(10))
            try await sut.refresh().execute()
            return (key: try await iterator.next(), value: try sut.resolve("limit", in: context))
        }

        #expect(contextTags.withLock { $0 } == expectedTags)
        #expect(actual.key == expectedKey)
        #expect(actual.value == expectedValue)
    }
}
