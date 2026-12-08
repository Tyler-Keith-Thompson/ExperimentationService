// Each test is self-contained; see OFREPVendorTests.swift. Each stubs its own MockRESTService,
// which answers each context by the targeting key in the request's body and counts the requests
// for each.
//
// No test sleeps. A fetch a resolve starts runs in the background, so a test waits for it to land
// by awaiting the keys it reports through `changes`, from an iterator made before the resolve; a
// fetch that must still be in flight waits on a SingleValueSubject the test sends. A test that
// needs a prepare to have decided before a fetch lands runs on a serial QueueExecutor of its own,
// so the task that prepares runs up to its first suspension before the test resumes.

import Afluent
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
import Testing

@Suite("OFREPVendor: contexts other than its own", .timeLimit(.minutes(1)))
struct OFREPVendorContextTests {
    @Test("A vendor answers for a context other than the one it first fetched, each with its own values")
    func answersForAnotherContext() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let own = EvaluationContext(targetingKey: "user-1")
        let other = EvaluationContext(targetingKey: "user-2", attributes: ["plan": .string("pro")])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let limit = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2") ? 2 : 1
            return DeferredTask {
                RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": \#(limit)}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedOther: FlagValue? = .int(2)
        let expectedOwn: FlagValue? = .int(1)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: own)
            try await sut.refresh().execute()

            await sut.prepare(for: other)
            return (
                other: try sut.resolve("limit", in: other),
                own: try sut.resolve("limit", in: own),
                empty: try sut.resolve("limit", in: EvaluationContext())
            )
        }

        #expect(actual.other == expectedOther)
        #expect(actual.own == expectedOwn)
        #expect(actual.empty == expectedOwn)
    }

    @Test("Fetches for another context and for the vendor's own reach the transport for its endpoint, carrying its header fields once")
    func fetchesCarryHeaderFields() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let endpoint = try #require(URL(string: "https://flags.example.com/ofrep/v1/evaluate/flags"))
        let own = EvaluationContext(targetingKey: "user-1")
        let other = EvaluationContext(targetingKey: "user-2")
        let transport = MockRESTServiceTransport()
        given(transport).send(.any, body: .any).willReturn(
            RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: endpoint)
        )
        let expectedAuthorization: [String] = ["Bearer key"]
        @Sendable func asks(for targetingKey: String) -> (Data?) -> Bool {
            { body in (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains(targetingKey) }
        }

        await withTestContainer {
            Container.RESTService.useProduction()
            Container.RESTServiceLogger.useProduction()
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in transport } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: own, headerFields: [.authorization: "Bearer key"])

            await sut.prepare(for: other)
            await sut.prepare(for: own)
        }

        verify(transport).send(
            .matching { $0.url == endpoint && $0.headerFields[values: .authorization] == expectedAuthorization },
            body: .matching(asks(for: "user-2"))
        ).called(.once)
        verify(transport).send(
            .matching { $0.url == endpoint && $0.headerFields[values: .authorization] == expectedAuthorization },
            body: .matching(asks(for: "user-1"))
        ).called(.once)
    }

    @Test("The first resolve for a new context throws notReady, fetches it, and reports its keys when they land")
    func firstResolveFetches() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask {
                RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
            }
        }
        let expectedKey: String? = "limit"
        let expectedValue: FlagValue? = .int(2)
        let expectedBody: Data? = Data(#"{"context":{"targetingKey":"user-2"}}"#.utf8)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            let first = Result { () throws(VendorError) in try sut.resolve("limit", in: context) }
            let key = try await iterator.next()
            return (first: first, key: key, value: try sut.resolve("limit", in: context))
        }

        #expect(actual.first == .failure(.notReady))
        #expect(actual.key == expectedKey)
        #expect(actual.value == expectedValue)
        verify(restService).request(.any, method: .value(.post), body: .value(expectedBody), requestModifier: .any).called(.once)
    }

    @Test("Resolving a context again while its fetch is in flight sends no second request")
    func inFlightFetchShared() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let requestStarted = SingleValueSubject<Void>()
        let release = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            try? requestStarted.send()
            return DeferredTask {
                try await release.execute()
                return RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedValue: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            _ = try? sut.resolve("limit", in: context)
            try await requestStarted.execute()
            let second = Result { () throws(VendorError) in try sut.resolve("limit", in: context) }
            let third = Result { () throws(VendorError) in try sut.resolve("other", in: context) }
            try release.send()
            _ = try await iterator.next()
            return (second: second, third: third, value: try sut.resolve("limit", in: context))
        }

        #expect(actual.second == .failure(.notReady))
        #expect(actual.third == .failure(.notReady))
        #expect(actual.value == expectedValue)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
    }

    @Test("Preparing a context already fetched returns at once, sending nothing")
    func preparedContextNotFetchedAgain() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask {
                RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
            }
        }
        let expected: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            await sut.prepare(for: context)
            await sut.prepare(for: context)
            return try sut.resolve("limit", in: context)
        }

        #expect(actual == expected)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
    }

    @Test("Resolving in an empty context, or the vendor's own, reads its own evaluations and fetches nothing")
    func ownContextNeverFetchedOnResolve() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let own = EvaluationContext(targetingKey: "user-1")
        let restService = MockRESTService()

        let actual = withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: own)
            return (
                empty: Result { () throws(VendorError) in try sut.resolve("limit", in: EvaluationContext()) },
                own: Result { () throws(VendorError) in try sut.resolve("limit", in: own) }
            )
        }

        #expect(actual.empty == .failure(.notReady))
        #expect(actual.own == .failure(.notReady))
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.never)
    }

    @Test("Preparing the vendor's own context refreshes it once while nothing has loaded, then sends nothing")
    func prepareOwnContext() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask {
                RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 1}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
            }
        }
        let expectedValue: FlagValue? = .int(1)
        let expectedStatus = OFREPVendor.Status.ready
        let expectedBody: Data? = Data(#"{"context":{}}"#.utf8)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            await sut.prepare(for: EvaluationContext())
            await sut.prepare(for: EvaluationContext())
            return (value: try sut.resolve("limit", in: EvaluationContext()), status: sut.status)
        }

        #expect(actual.value == expectedValue)
        #expect(actual.status == expectedStatus)
        verify(restService).request(.any, method: .any, body: .value(expectedBody), requestModifier: .any).called(.once)
    }

    @Test("A context whose fetch fails throws failed for that context alone")
    func failedFetchIsThatContextsAlone() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let other = EvaluationContext(targetingKey: "user-2")
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isOther = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            return DeferredTask {
                guard !isOther else {
                    throw try HTTPServerError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .internalServerError),
                        data: Data(),
                        url: url
                    )
                }
                return RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 1}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedOwn: FlagValue? = .int(1)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            try await sut.refresh().execute()

            await sut.prepare(for: other)
            return (
                other: Result { () throws(VendorError) in try sut.resolve("limit", in: other) },
                own: try sut.resolve("limit", in: EvaluationContext()),
                status: sut.status
            )
        }

        #expect(actual.other == .failure(.failed))
        #expect(actual.own == expectedOwn)
        #expect(actual.status == .ready)
    }

    @Test("Cancelling a prepare that waits for a fetch returns at once, and the fetch still lands for everyone")
    func cancelledPrepareReturns() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let requestStarted = SingleValueSubject<Void>()
        let release = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            try? requestStarted.send()
            return DeferredTask {
                try await release.execute()
                return RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedValue: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()
            let preparing = Task { await sut.prepare(for: context) }
            try await requestStarted.execute()

            // The stub never answers until `release`, so this returns only because cancelling does.
            preparing.cancel()
            await preparing.value
            let whileInFlight = Result { () throws(VendorError) in try sut.resolve("limit", in: context) }
            try release.send()
            _ = try await iterator.next()
            return (whileInFlight: whileInFlight, value: try sut.resolve("limit", in: context))
        }

        #expect(actual.whileInFlight == .failure(.notReady))
        #expect(actual.value == expectedValue)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
    }

    @Test("A prepare after a resolve started a context's fetch joins it, waits for its values and sends no second request")
    func prepareJoinsResolveStartedFetch() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let requestStarted = SingleValueSubject<Void>()
        let preparing = SingleValueSubject<Void>()
        let release = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            try? requestStarted.send()
            return DeferredTask {
                try await release.execute()
                return RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let executor: QueueExecutor = .queue(label: "prepareJoinsResolveStartedFetch")
        let expected: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            return try await withTaskExecutorPreference(executor) {
                _ = try? sut.resolve("limit", in: context)
                try await requestStarted.execute()

                let prepared = Task(executorPreference: executor) { () async -> FlagValue? in
                    try? preparing.send()
                    await sut.prepare(for: context)
                    return try? sut.resolve("limit", in: context)
                }
                // On the serial executor, the prepare has joined the fetch by the time this resumes.
                try await preparing.execute()
                try release.send()
                return await prepared.value
            }
        }

        #expect(actual == expected)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
    }

    @Test("The vendor's own context, prepared maxAge after its last refresh, refreshes in the background and returns at once")
    func prepareAgedOwnContextInBackground() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let release = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 1}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    try await release.execute()
                    return RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8),
                        response: HTTPResponse(status: .ok),
                        url: url
                    )
                }
            }
        let expected: [FlagValue?] = [.int(1), .int(2)]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL, contextCacheLimits: limits)
            await sut.prepare(for: EvaluationContext())
            var iterator = sut.changes.makeAsyncIterator()

            await clock.advance(by: .seconds(30))
            // The refresh waits on `release`, so this returns only because it doesn't wait for it.
            await sut.prepare(for: EvaluationContext())
            let before = try sut.resolve("limit", in: EvaluationContext())
            try release.send()
            _ = try await iterator.next()
            return [before, try sut.resolve("limit", in: EvaluationContext())]
        }

        #expect(actual == expected)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(2)
    }
}
