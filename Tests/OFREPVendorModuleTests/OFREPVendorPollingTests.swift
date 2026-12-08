// Each test is self-contained; see OFREPVendorTests.swift. The polling loop sleeps on a TestClock
// the test advances, and runs in a task the test cancels and awaits before its container closes.
//
// No test sleeps. The loop reads its start time before each request, so a test that has seen a
// request (a SingleValueSubject its stub sends) or its changes can advance the clock past the
// next deadline: the loop then wakes, or finds the deadline passed when it goes to sleep. A test
// that must show the loop is waiting, not about to send, waits for it to sleep: TestClock's
// checkSuspension throws once a sleep is pending.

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

@Suite("OFREPVendor: polling", .timeLimit(.minutes(1)))
struct OFREPVendorPollingTests {
    @Test("Advancing the clock past the interval refreshes, and a changed flag's stream emits its new value")
    func pollRefreshes() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 3}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 4}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expected: [Int?] = [0, 3, 4]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let vendor = OFREPVendor(baseURL: baseURL)
            let sut = FlagClient(vendor: vendor)
            var iterator = sut.values(of: FeatureFlag("limit", default: 0)).makeAsyncIterator()

            let initial = try await iterator.next()
            let polling = Task { try await vendor.run(pollingEvery: .seconds(30)) }
            let loaded = try await iterator.next()
            await clock.advance(by: .seconds(31))
            let refreshed = try await iterator.next()
            polling.cancel()
            _ = await polling.result
            return [initial, loaded, refreshed]
        }

        #expect(actual == expected)
    }

    @Test("A 429's Retry-After holds the next refresh back past the interval, until that many seconds have passed")
    func retryAfterHonoured() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let rateLimited = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                try? rateLimited.send()
                return DeferredTask<RESTServiceResponse> {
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
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 4}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expectedHeld = OFREPVendor.Status.failed(.rateLimited)
        let expectedKey: String? = "limit"
        let expectedStatus = OFREPVendor.Status.ready

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            let polling = Task { try await sut.run(pollingEvery: .seconds(30)) }
            try await rateLimited.execute()
            await clock.advance(by: .seconds(31))
            while true {
                do { try await clock.checkSuspension() } catch { break }
            }
            let held = sut.status
            verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
            await clock.advance(by: .seconds(89))
            let key = try await iterator.next()
            polling.cancel()
            _ = await polling.result
            return (held: held, key: key, status: sut.status)
        }

        #expect(actual.held == expectedHeld)
        #expect(actual.key == expectedKey)
        #expect(actual.status == expectedStatus)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(2)
    }

    @Test("A 5xx's Retry-After holds the next refresh back past the interval too")
    func serverRetryAfter() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let unavailable = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            try? unavailable.send()
            return DeferredTask<RESTServiceResponse> {
                throw try HTTPServerError(
                    request: HTTPRequest(method: .post, url: url),
                    response: HTTPResponse(status: .serviceUnavailable, headerFields: [.retryAfter: "120"]),
                    data: Data(),
                    url: url
                )
            }
        }
        let expected = OFREPVendor.Status.failed(.serverError)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)

            let polling = Task { try await sut.run(pollingEvery: .seconds(30)) }
            try await unavailable.execute()
            await clock.advance(by: .seconds(31))
            while true {
                do { try await clock.checkSuspension() } catch { break }
            }
            verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
            polling.cancel()
            _ = await polling.result
            return sut.status
        }

        #expect(actual == expected)
    }

    @Test("A Retry-After date still to come holds the next refresh back past the interval")
    func retryAfterDate() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let rateLimited = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            try? rateLimited.send()
            return DeferredTask<RESTServiceResponse> {
                throw try HTTPClientError(
                    request: HTTPRequest(method: .post, url: url),
                    response: HTTPResponse(status: .tooManyRequests, headerFields: [.retryAfter: "Fri, 01 Jan 2100 00:00:00 GMT"]),
                    data: Data(),
                    url: url
                )
            }
        }
        let expected = OFREPVendor.Status.failed(.rateLimited)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)

            let polling = Task { try await sut.run(pollingEvery: .seconds(30)) }
            try await rateLimited.execute()
            await clock.advance(by: .seconds(31))
            while true {
                do { try await clock.checkSuspension() } catch { break }
            }
            verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
            polling.cancel()
            _ = await polling.result
            return sut.status
        }

        #expect(actual == expected)
    }

    @Test("A Retry-After shorter than the interval leaves the interval's wait", arguments: ["0", "10"])
    func shortRetryAfter(retryAfter: String) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let rateLimited = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                try? rateLimited.send()
                return DeferredTask<RESTServiceResponse> {
                    throw try HTTPClientError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .tooManyRequests, headerFields: [.retryAfter: retryAfter]),
                        data: Data(),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 4}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expectedKey: String? = "limit"

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            let polling = Task { try await sut.run(pollingEvery: .seconds(30)) }
            try await rateLimited.execute()
            await clock.advance(by: .seconds(11))
            while true {
                do { try await clock.checkSuspension() } catch { break }
            }
            verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
            await clock.advance(by: .seconds(20))
            let key = try await iterator.next()
            polling.cancel()
            _ = await polling.result
            return key
        }

        #expect(actual == expectedKey)
    }

    @Test("A Retry-After that breaks the grammar, or names a date already past, leaves the interval's wait", arguments: [
        "soon", "-5", "Wed, 21 Oct 2015 07:28:00 GMT", ""
    ])
    func unreadableRetryAfter(retryAfter: String) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let rateLimited = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                try? rateLimited.send()
                return DeferredTask<RESTServiceResponse> {
                    throw try HTTPClientError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .tooManyRequests, headerFields: [.retryAfter: retryAfter]),
                        data: Data(),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 4}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expected: String? = "limit"

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            let polling = Task { try await sut.run(pollingEvery: .seconds(30)) }
            try await rateLimited.execute()
            await clock.advance(by: .seconds(31))
            let key = try await iterator.next()
            polling.cancel()
            _ = await polling.result
            return key
        }

        #expect(actual == expected)
    }

    @Test("A Retry-After counts only for the refresh after the 429")
    func retryAfterClears() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let rateLimited = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                try? rateLimited.send()
                return DeferredTask<RESTServiceResponse> {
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
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 4}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 5}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expected: [String?] = ["limit", "limit"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            let polling = Task { try await sut.run(pollingEvery: .seconds(30)) }
            try await rateLimited.execute()
            await clock.advance(by: .seconds(121))
            let first = try await iterator.next()
            await clock.advance(by: .seconds(31))
            let second = try await iterator.next()
            polling.cancel()
            _ = await polling.result
            return [first, second]
        }

        #expect(actual == expected)
    }

    @Test("A failed refresh doesn't end polling")
    func failureKeepsPolling() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let failed = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { _, _, _, _ in
                try? failed.send()
                return DeferredTask<RESTServiceResponse> {
                    throw RESTServiceError.transportFailed(.notSent)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 4}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expected: String? = "limit"

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            let polling = Task { try await sut.run(pollingEvery: .seconds(30)) }
            try await failed.execute()
            await clock.advance(by: .seconds(31))
            let key = try await iterator.next()
            polling.cancel()
            _ = await polling.result
            return key
        }

        #expect(actual == expected)
    }

    @Test("Cancelling the task polling ends it without an error")
    func cancellationEnds() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let sent = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            try? sent.send()
            return DeferredTask { RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url) }
        }
        let expectedEnded = true

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)

            let polling = Task { try await sut.run(pollingEvery: .seconds(30)) }
            try await sent.execute()
            polling.cancel()
            let result = await polling.result
            if case .success = result {
                return true
            }
            return false
        }

        #expect(actual == expectedEnded)
    }

    @Test("A polling interval of zero or less throws NonPositivePollInterval and sends nothing", arguments: [
        Duration.zero, .seconds(-1), .nanoseconds(-1)
    ])
    func nonPositiveInterval(interval: Duration) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        let expected: NonPositivePollInterval? = NonPositivePollInterval()

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            do throws(NonPositivePollInterval) {
                try await sut.run(pollingEvery: interval)
                return NonPositivePollInterval?.none
            } catch {
                return error
            }
        }

        #expect(actual == expected)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.never)
    }

    @Test("The shortest positive interval polls")
    func shortestInterval() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let clock = TestClock()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 3}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 4}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expected: [String?] = ["limit", "limit"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            let polling = Task { try await sut.run(pollingEvery: .nanoseconds(1)) }
            let first = try await iterator.next()
            await clock.advance(by: .nanoseconds(2))
            let second = try await iterator.next()
            polling.cancel()
            _ = await polling.result
            return [first, second]
        }

        #expect(actual == expected)
    }
}
