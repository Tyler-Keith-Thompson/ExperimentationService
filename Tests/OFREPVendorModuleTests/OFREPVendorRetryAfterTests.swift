// Each test is self-contained; see OFREPVendorTests.swift. Each stubs its own MockRESTService,
// which answers each context by the targeting key in the request's body and records the requests
// it gets. Retry-After waits run on a TestClock the test advances.
//
// No test sleeps. A prepare for a context not fetched yet waits for the fetch it starts, so one
// that returns without values shows the vendor sent nothing; a fetch a resolve starts is awaited
// through the keys it reports. A polling test advances the clock only once polling sleeps on it:
// AfluentTesting's wait(until:) on the real clock, as TestClock's checkSuspension throws once a
// sleep is pending.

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

@Suite("OFREPVendor: a server's Retry-After", .timeLimit(.minutes(1)))
struct OFREPVendorRetryAfterTests {
    @Test("A 429 for one context holds back a new context's fetch until the Retry-After passes, then its first resolve fetches it")
    func rateLimitHoldsOtherContexts() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let limited = EvaluationContext(targetingKey: "user-2")
        let other = EvaluationContext(targetingKey: "user-3")
        let clock = TestClock()
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isLimited = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            requests.withLock { $0.append(isLimited ? "user-2" : "user-3") }
            return DeferredTask {
                guard !isLimited else {
                    throw try HTTPClientError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .tooManyRequests, headerFields: [.retryAfter: "120"]),
                        data: Data(),
                        url: url
                    )
                }
                return RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 3}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedValue: FlagValue? = .int(3)
        let expectedRequests = ["user-2", "user-3"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            await sut.prepare(for: limited)

            await sut.prepare(for: other)
            let held = Result { () throws(VendorError) in try sut.resolve("limit", in: other) }
            await clock.advance(by: .seconds(119))
            await sut.prepare(for: other)
            let stillHeld = Result { () throws(VendorError) in try sut.resolve("limit", in: other) }
            await clock.advance(by: .seconds(1))
            var iterator = sut.changes.makeAsyncIterator()
            let first = Result { () throws(VendorError) in try sut.resolve("limit", in: other) }
            _ = try await iterator.next()
            return (held: held, stillHeld: stillHeld, first: first, value: try sut.resolve("limit", in: other))
        }

        #expect(actual.held == .failure(.notReady))
        #expect(actual.stillHeld == .failure(.notReady))
        #expect(actual.first == .failure(.notReady))
        #expect(actual.value == expectedValue)
        #expect(requests.withLock { $0 } == expectedRequests)
    }

    @Test("A Retry-After date counts from the response's Date field: with the server's clock skewed, the hold is Retry-After minus Date")
    func retryAfterDateCountsFromDateField() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let limited = EvaluationContext(targetingKey: "user-2")
        let other = EvaluationContext(targetingKey: "user-3")
        let clock = TestClock()
        // Decades behind the local clock: measured against it, this Retry-After date has passed.
        let serverDate = "Sun, 06 Nov 1994 08:49:37 GMT"
        let retryAfter = "Sun, 06 Nov 1994 08:51:37 GMT"
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isLimited = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            requests.withLock { $0.append(isLimited ? "user-2" : "user-3") }
            return DeferredTask {
                guard !isLimited else {
                    throw try HTTPClientError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(
                            status: .tooManyRequests,
                            headerFields: [.date: serverDate, .retryAfter: retryAfter]
                        ),
                        data: Data(),
                        url: url
                    )
                }
                return RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 4}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedValue: FlagValue? = .int(4)
        let expectedRequests = ["user-2", "user-3"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            await sut.prepare(for: limited)

            await clock.advance(by: .seconds(119))
            await sut.prepare(for: other)
            let held = Result { () throws(VendorError) in try sut.resolve("limit", in: other) }
            await clock.advance(by: .seconds(1))
            await sut.prepare(for: other)
            return (held: held, value: try sut.resolve("limit", in: other))
        }

        #expect(actual.held == .failure(.notReady))
        #expect(actual.value == expectedValue)
        #expect(requests.withLock { $0 } == expectedRequests)
    }

    // The two tests below read the local clock, which is what they pin: the Retry-After date is an
    // hour from when the test starts, so the hold is an hour less the moments the test takes to
    // get the response, which the minute's margin covers on any machine.
    @Test("A Retry-After date on a response without a Date field counts from the local clock")
    func retryAfterDateWithoutDateFieldCountsFromLocalClock() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let limited = EvaluationContext(targetingKey: "user-2")
        let other = EvaluationContext(targetingKey: "user-3")
        let clock = TestClock()
        let retryAfter = RetryAfter.httpDate(Date().addingTimeInterval(3600)).fieldValue
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isLimited = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            requests.withLock { $0.append(isLimited ? "user-2" : "user-3") }
            return DeferredTask {
                guard !isLimited else {
                    throw try HTTPClientError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .tooManyRequests, headerFields: [.retryAfter: retryAfter]),
                        data: Data(),
                        url: url
                    )
                }
                return RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 5}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedValue: FlagValue? = .int(5)
        let expectedRequests = ["user-2", "user-3"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            await sut.prepare(for: limited)

            await clock.advance(by: .seconds(3540))
            await sut.prepare(for: other)
            let held = Result { () throws(VendorError) in try sut.resolve("limit", in: other) }
            await clock.advance(by: .seconds(60))
            await sut.prepare(for: other)
            return (held: held, value: try sut.resolve("limit", in: other))
        }

        #expect(actual.held == .failure(.notReady))
        #expect(actual.value == expectedValue)
        #expect(requests.withLock { $0 } == expectedRequests)
    }

    @Test("A Retry-After date on a response whose Date field doesn't parse counts from the local clock")
    func retryAfterDateWithMalformedDateFieldCountsFromLocalClock() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let limited = EvaluationContext(targetingKey: "user-2")
        let other = EvaluationContext(targetingKey: "user-3")
        let clock = TestClock()
        let serverDate = "yesterday"
        let retryAfter = RetryAfter.httpDate(Date().addingTimeInterval(3600)).fieldValue
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isLimited = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            requests.withLock { $0.append(isLimited ? "user-2" : "user-3") }
            return DeferredTask {
                guard !isLimited else {
                    throw try HTTPServerError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(
                            status: .serviceUnavailable,
                            headerFields: [.date: serverDate, .retryAfter: retryAfter]
                        ),
                        data: Data(),
                        url: url
                    )
                }
                return RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 6}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedValue: FlagValue? = .int(6)
        let expectedRequests = ["user-2", "user-3"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            await sut.prepare(for: limited)

            await clock.advance(by: .seconds(3540))
            await sut.prepare(for: other)
            let held = Result { () throws(VendorError) in try sut.resolve("limit", in: other) }
            await clock.advance(by: .seconds(60))
            await sut.prepare(for: other)
            return (held: held, value: try sut.resolve("limit", in: other))
        }

        #expect(actual.held == .failure(.notReady))
        #expect(actual.value == expectedValue)
        #expect(requests.withLock { $0 } == expectedRequests)
    }

    @Test("A Retry-After for another context holds back preparing the vendor's own, which loads once it passes")
    func retryAfterHoldsOwnPrepare() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let limited = EvaluationContext(targetingKey: "user-2")
        let clock = TestClock()
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isLimited = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            requests.withLock { $0.append(isLimited ? "user-2" : "own") }
            return DeferredTask {
                guard !isLimited else {
                    throw try HTTPServerError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .serviceUnavailable, headerFields: [.retryAfter: "120"]),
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
        let expectedRequests = ["user-2", "own"]

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            await sut.prepare(for: limited)

            await sut.prepare(for: EvaluationContext())
            let held = sut.status
            await clock.advance(by: .seconds(120))
            await sut.prepare(for: EvaluationContext())
            return (held: held, passed: sut.status)
        }

        #expect(actual.held == .notLoaded)
        #expect(actual.passed == .ready)
        #expect(requests.withLock { $0 } == expectedRequests)
    }

    @Test("A refresh while another context's Retry-After holds requests back throws its failure, sends nothing and changes nothing")
    func refreshHeld() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let limited = EvaluationContext(targetingKey: "user-2")
        let switched = EvaluationContext(targetingKey: "user-1")
        let clock = TestClock()
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isLimited = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            requests.withLock { $0.append(isLimited ? "user-2" : "own") }
            return DeferredTask {
                guard !isLimited else {
                    throw try HTTPServerError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .serviceUnavailable, headerFields: [.retryAfter: "120"]),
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
        let expectedFailure: OFREPVendor.Failure? = .serverError
        let expectedRequests = ["user-2", "own"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            await sut.prepare(for: limited)

            let failure: OFREPVendor.Failure?
            do {
                try await sut.refresh(for: switched).execute()
                failure = nil
            } catch {
                failure = error as? OFREPVendor.Failure
            }
            let held = (status: sut.status, context: sut.context)
            await clock.advance(by: .seconds(120))
            try await sut.refresh(for: switched).execute()
            return (failure: failure, held: held, passed: sut.status)
        }

        #expect(actual.failure == expectedFailure)
        #expect(actual.held.status == .notLoaded)
        #expect(actual.held.context == EvaluationContext())
        #expect(actual.passed == .ready)
        #expect(requests.withLock { $0 } == expectedRequests)
    }

    @Test("A Retry-After on the vendor's own refresh holds back another context's first fetch")
    func ownRetryAfterHoldsOtherContexts() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let other = EvaluationContext(targetingKey: "user-2")
        let clock = TestClock()
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isOther = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            requests.withLock { $0.append(isOther ? "user-2" : "own") }
            return DeferredTask {
                guard isOther else {
                    throw try HTTPClientError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .tooManyRequests, headerFields: [.retryAfter: "60"]),
                        data: Data(),
                        url: url
                    )
                }
                return RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedValue: FlagValue? = .int(2)
        let expectedRequests = ["own", "user-2"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            _ = try? await sut.refresh().execute()

            await sut.prepare(for: other)
            let held = Result { () throws(VendorError) in try sut.resolve("limit", in: other) }
            await clock.advance(by: .seconds(60))
            await sut.prepare(for: other)
            return (held: held, value: try sut.resolve("limit", in: other))
        }

        #expect(actual.held == .failure(.notReady))
        #expect(actual.value == expectedValue)
        #expect(requests.withLock { $0 } == expectedRequests)
    }

    @Test("Polling held back by another context's Retry-After refreshes as soon as the wait passes, not at the interval after it")
    func pollingResumesWhenHoldPasses() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let limited = EvaluationContext(targetingKey: "user-2")
        let clock = TestClock()
        let requests = Mutex<[String]>([])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let isLimited = (body.flatMap { String(bytes: $0, encoding: .utf8) } ?? "").contains("user-2")
            requests.withLock { $0.append(isLimited ? "user-2" : "own") }
            return DeferredTask {
                guard !isLimited else {
                    throw try HTTPClientError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .tooManyRequests, headerFields: [.retryAfter: "100"]),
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
        let expectedHeld = ["user-2"]
        let expectedRequests = ["user-2", "own"]

        let held = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            await sut.prepare(for: limited)
            let polling = Task { try await sut.run(pollingEvery: .seconds(30)) }

            // Polling's first refresh is held, so it sleeps until the wait passes, 100 seconds on.
            try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(10))
            await clock.advance(by: .seconds(99))
            try await wait(until: (try? await clock.checkSuspension()) == nil, timeout: .seconds(10))
            let held = requests.withLock { $0 }
            await clock.advance(by: .seconds(1))
            try await wait(until: requests.withLock { $0.count } == 2, timeout: .seconds(10))
            polling.cancel()
            _ = await polling.result
            return held
        }

        #expect(held == expectedHeld)
        #expect(requests.withLock { $0 } == expectedRequests)
    }
}
