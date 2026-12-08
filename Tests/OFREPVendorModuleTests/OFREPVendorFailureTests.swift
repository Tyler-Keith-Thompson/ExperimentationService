// Each test is self-contained; see OFREPVendorTests.swift. Each failure the server or RESTService
// can produce is shown from the caller's side: the typed failure the refresh throws, the vendor's
// status, and the flag's default with a vendorFailure reason through a client.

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

@Suite("OFREPVendor: failures", .timeLimit(.minutes(1)))
struct OFREPVendorFailureTests {
    @Test("A 401 gives the caller the flag's default, and the vendor reports unauthorized")
    func unauthorized() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask<RESTServiceResponse> {
                throw try HTTPClientError(
                    request: HTTPRequest(method: .post, url: url),
                    response: HTTPResponse(status: .unauthorized),
                    data: Data(#"{"errorDetails": "bad key"}"#.utf8),
                    url: url
                )
            }
        }
        let expectedFailure: OFREPVendor.Failure? = .unauthorized
        let expectedStatus = OFREPVendor.Status.failed(.unauthorized)
        let expectedEvaluation = FlagEvaluation(value: false, reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let vendor = OFREPVendor(baseURL: baseURL, headerFields: [.authorization: "Bearer revoked"])
            let sut = FlagClient(vendor: vendor)
            let failure: OFREPVendor.Failure?
            do {
                try await vendor.refresh().execute()
                failure = nil
            } catch {
                failure = error as? OFREPVendor.Failure
            }
            return (failure: failure, status: vendor.status, evaluation: sut.evaluation(of: FeatureFlag("new-checkout", default: false)))
        }

        #expect(actual.failure == expectedFailure)
        #expect(actual.status == expectedStatus)
        #expect(actual.evaluation == expectedEvaluation)
    }

    @Test("A 429 gives the caller the flag's default, and the vendor reports rateLimited")
    func rateLimited() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask<RESTServiceResponse> {
                throw try HTTPClientError(
                    request: HTTPRequest(method: .post, url: url),
                    response: HTTPResponse(status: .tooManyRequests, headerFields: [.retryAfter: "120"]),
                    data: Data(),
                    url: url
                )
            }
        }
        let expectedFailure: OFREPVendor.Failure? = .rateLimited
        let expectedStatus = OFREPVendor.Status.failed(.rateLimited)
        let expectedEvaluation = FlagEvaluation(value: 3, reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let vendor = OFREPVendor(baseURL: baseURL)
            let sut = FlagClient(vendor: vendor)
            let failure: OFREPVendor.Failure?
            do {
                try await vendor.refresh().execute()
                failure = nil
            } catch {
                failure = error as? OFREPVendor.Failure
            }
            return (failure: failure, status: vendor.status, evaluation: sut.evaluation(of: FeatureFlag("limit", default: 3)))
        }

        #expect(actual.failure == expectedFailure)
        #expect(actual.status == expectedStatus)
        #expect(actual.evaluation == expectedEvaluation)
    }

    @Test("A body that isn't a bulk evaluation gives the caller the flag's default, and the vendor reports malformedResponse")
    func malformed() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: Data("<html>Bad gateway</html>".utf8), response: HTTPResponse(status: .ok), url: url) }
        }
        let expectedFailure: OFREPVendor.Failure? = .malformedResponse
        let expectedStatus = OFREPVendor.Status.failed(.malformedResponse)
        let expectedEvaluation = FlagEvaluation(value: "light", reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let vendor = OFREPVendor(baseURL: baseURL)
            let sut = FlagClient(vendor: vendor)
            let failure: OFREPVendor.Failure?
            do {
                try await vendor.refresh().execute()
                failure = nil
            } catch {
                failure = error as? OFREPVendor.Failure
            }
            return (failure: failure, status: vendor.status, evaluation: sut.evaluation(of: FeatureFlag("theme", default: "light")))
        }

        #expect(actual.failure == expectedFailure)
        #expect(actual.status == expectedStatus)
        #expect(actual.evaluation == expectedEvaluation)
    }

    @Test("Each body that isn't a bulk evaluation fails with malformedResponse", arguments: [
        "",
        "not json",
        "[]",
        "{}",
        #"{"flags": 3}"#,
        #"{"flags": [{"value": true}]}"#,
        #"{"flags": [{"key": 3, "value": true}]}"#,
        #"{"flags": [{"key": "limit"}]}"#,
        #"{"flags": [{"key": "limit", "value": 1}"#
    ])
    func malformedBodies(body: String) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let data = Data(body.utf8)
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: data, response: HTTPResponse(status: .ok), url: url) }
        }
        let expected = OFREPVendor.Status.failed(.malformedResponse)

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            _ = try? await sut.refresh().execute()
            return sut.status
        }

        #expect(actual == expected)
    }

    @Test("Each 4xx RESTService throws fails with its failure", arguments: [
        (400, OFREPVendor.Failure.invalidContext),
        (401, .unauthorized),
        (403, .unauthorized),
        (429, .rateLimited),
        (404, .unexpectedStatus),
        (418, .unexpectedStatus),
        (499, .unexpectedStatus)
    ])
    func clientErrorStatuses(code: Int, failure: OFREPVendor.Failure) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask<RESTServiceResponse> {
                throw try HTTPClientError(
                    request: HTTPRequest(method: .post, url: url),
                    response: HTTPResponse(status: .init(code: code)),
                    data: Data(),
                    url: url
                )
            }
        }
        let expectedFailure: OFREPVendor.Failure? = failure
        let expectedStatus = OFREPVendor.Status.failed(failure)

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            let thrown: OFREPVendor.Failure?
            do {
                try await sut.refresh().execute()
                thrown = nil
            } catch {
                thrown = error as? OFREPVendor.Failure
            }
            return (failure: thrown, status: sut.status)
        }

        #expect(actual.failure == expectedFailure)
        #expect(actual.status == expectedStatus)
    }

    @Test("Each 5xx RESTService throws fails with serverError", arguments: [500, 503, 599])
    func serverErrorStatuses(code: Int) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask<RESTServiceResponse> {
                throw try HTTPServerError(
                    request: HTTPRequest(method: .post, url: url),
                    response: HTTPResponse(status: .init(code: code)),
                    data: Data(),
                    url: url
                )
            }
        }
        let expectedFailure: OFREPVendor.Failure? = .serverError
        let expectedStatus = OFREPVendor.Status.failed(.serverError)

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            let thrown: OFREPVendor.Failure?
            do {
                try await sut.refresh().execute()
                thrown = nil
            } catch {
                thrown = error as? OFREPVendor.Failure
            }
            return (failure: thrown, status: sut.status)
        }

        #expect(actual.failure == expectedFailure)
        #expect(actual.status == expectedStatus)
    }

    @Test("A status outside 100 through 599 fails with serverError, as RESTService throws it as a 500", arguments: [0, 99, 600, 999])
    func outOfRangeStatuses(code: Int) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let endpoint = try #require(URL(string: "https://flags.example.com/ofrep/v1/evaluate/flags"))
        let transport = MockRESTServiceTransport()
        given(transport).send(.any, body: .any).willReturn(
            RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .init(code: code)), url: endpoint)
        )
        let expectedFailure: OFREPVendor.Failure? = .serverError
        let expectedStatus = OFREPVendor.Status.failed(.serverError)

        let actual = await withTestContainer {
            Container.RESTService.useProduction()
            Container.RESTServiceLogger.useProduction()
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in transport } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            let thrown: OFREPVendor.Failure?
            do {
                try await sut.refresh().execute()
                thrown = nil
            } catch {
                thrown = error as? OFREPVendor.Failure
            }
            return (failure: thrown, status: sut.status)
        }

        #expect(actual.failure == expectedFailure)
        #expect(actual.status == expectedStatus)
    }

    @Test("A status RESTService returns that is neither 2xx nor 304 fails with unexpectedStatus", arguments: [199, 301, 307, 399])
    func unexpectedReturnedStatuses(code: Int) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .init(code: code)), url: url) }
        }
        let expected = OFREPVendor.Status.failed(.unexpectedStatus)

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            _ = try? await sut.refresh().execute()
            return sut.status
        }

        #expect(actual == expected)
    }

    @Test("Each failure RESTService throws for a request that got no response fails with unreachable", arguments: [
        RESTServiceError.transportFailed(.notSent),
        .transportFailed(.timedOut),
        .transportFailed(.connectionLost),
        .transportFailed(.other),
        .notHTTPResponse,
        .invalidRequest
    ])
    func transportFailures(error: RESTServiceError) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { _, _, _, _ in
            DeferredTask<RESTServiceResponse> { throw error }
        }
        let expected = OFREPVendor.Status.failed(.unreachable)

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            _ = try? await sut.refresh().execute()
            return sut.status
        }

        #expect(actual == expected)
    }

    @Test("A request RESTService couldn't send fails with unreachable")
    func unreachable() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { _, _, _, _ in
            DeferredTask<RESTServiceResponse> { throw RESTServiceError.transportFailed(.notSent) }
        }
        let expectedFailure: OFREPVendor.Failure? = .unreachable
        let expectedStatus = OFREPVendor.Status.failed(.unreachable)
        let expectedEvaluation = FlagEvaluation(value: 0, reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let vendor = OFREPVendor(baseURL: baseURL)
            let failure: OFREPVendor.Failure?
            do {
                try await vendor.refresh().execute()
                failure = nil
            } catch {
                failure = error as? OFREPVendor.Failure
            }
            return (failure: failure, status: vendor.status, evaluation: FlagClient(vendor: vendor).evaluation(of: FeatureFlag("limit", default: 0)))
        }

        #expect(actual.failure == expectedFailure)
        #expect(actual.status == expectedStatus)
        #expect(actual.evaluation == expectedEvaluation)
    }

    @Test("A failure after a successful refresh keeps serving its values and reports them stale")
    func staleAfterFailure() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 7}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask<RESTServiceResponse> {
                    throw try HTTPClientError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .unauthorized),
                        data: Data(),
                        url: url
                    )
                }
            }
        let expectedStatus = OFREPVendor.Status.stale(.unauthorized)
        let expectedEvaluation = FlagEvaluation(value: 7, reason: .resolved(by: "OFREPVendor"))

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let vendor = OFREPVendor(baseURL: baseURL)

            try await vendor.refresh().execute()
            _ = try? await vendor.refresh().execute()
            return (status: vendor.status, evaluation: FlagClient(vendor: vendor).evaluation(of: FeatureFlag("limit", default: 0)))
        }

        #expect(actual.status == expectedStatus)
        #expect(actual.evaluation == expectedEvaluation)
    }

    @Test("A failure reports no changed key")
    func failureReportsNothing() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "limit", "value": 7}, {"key": "marker", "value": 0}]}"#.utf8),
                        response: HTTPResponse(status: .ok),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask<RESTServiceResponse> {
                    throw try HTTPServerError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .internalServerError),
                        data: Data(),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "limit", "value": 7}, {"key": "marker", "value": 1}]}"#.utf8),
                        response: HTTPResponse(status: .ok),
                        url: url
                    )
                }
            }
        let expected: [String] = ["limit", "marker", "marker"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            try await sut.refresh().execute()
            _ = try? await sut.refresh().execute()
            try await sut.refresh().execute()
            var reported = [String]()
            var markers = 0
            while let key = try await iterator.next() {
                reported.append(key)
                if key == "marker" { markers += 1 }
                if markers == 2 { break }
            }
            return reported
        }

        #expect(actual == expected)
    }

    @Test("A success after failures with nothing cached reports every key and makes the vendor ready")
    func recoveryReportsEveryKey() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask<RESTServiceResponse> {
                    throw try HTTPServerError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .internalServerError),
                        data: Data(),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "b", "value": 1}, {"key": "a", "value": 2}]}"#.utf8),
                        response: HTTPResponse(status: .ok),
                        url: url
                    )
                }
            }
        let expectedChanges: [String] = ["a", "b"]
        let expectedStatus = OFREPVendor.Status.ready

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            _ = try? await sut.refresh().execute()
            try await sut.refresh().execute()
            var reported = [String]()
            while let key = try await iterator.next() {
                reported.append(key)
                if key == "b" { break }
            }
            return (changes: reported, status: sut.status)
        }

        #expect(actual.changes == expectedChanges)
        #expect(actual.status == expectedStatus)
    }

    @Test("A context JSON can't hold fails with invalidContext and sends nothing")
    func unencodableContext() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["score": .double(.infinity)])
        let expectedFailure: OFREPVendor.Failure? = .invalidContext
        let expectedStatus = OFREPVendor.Status.failed(.invalidContext)

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: context)
            let failure: OFREPVendor.Failure?
            do {
                try await sut.refresh().execute()
                failure = nil
            } catch {
                failure = error as? OFREPVendor.Failure
            }
            return (failure: failure, status: sut.status)
        }

        #expect(actual.failure == expectedFailure)
        #expect(actual.status == expectedStatus)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.never)
    }

    @Test("A cancelled refresh throws CancellationError and changes nothing")
    func cancelled() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let sent = SingleValueSubject<Void>()
        let never = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            try? sent.send()
            return DeferredTask {
                try await never.execute()
                return RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url)
            }
        }
        let expectedCancelled = true
        let expectedStatus = OFREPVendor.Status.notLoaded

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            let refreshing = Task { try await sut.refresh().execute() }
            try await sent.execute()
            refreshing.cancel()
            let result = await refreshing.result
            let cancelled: Bool
            if case .failure(let error) = result {
                cancelled = error is CancellationError
            } else {
                cancelled = false
            }
            return (cancelled: cancelled, status: sut.status)
        }

        #expect(actual.cancelled == expectedCancelled)
        #expect(actual.status == expectedStatus)
    }

    @Test("A refresh cancelled while its request fails anyway fails with CancellationError and records no failure")
    func cancelledTransport() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let sent = SingleValueSubject<Void>()
        let never = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            try? sent.send()
            return DeferredTask {
                do {
                    try await never.execute()
                } catch {
                    // A failure rather than CancellationError, so the vendor itself must notice
                    // that its refresh was cancelled.
                    throw RESTServiceError.transportFailed(.other)
                }
                return RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url)
            }
        }
        let expectedCancelled = true
        let expectedStatus = OFREPVendor.Status.notLoaded

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            let refreshing = Task { try await sut.refresh().execute() }
            try await sent.execute()
            refreshing.cancel()
            let result = await refreshing.result
            let cancelled: Bool
            if case .failure(let error) = result {
                cancelled = error is CancellationError
            } else {
                cancelled = false
            }
            return (cancelled: cancelled, status: sut.status)
        }

        #expect(actual.cancelled == expectedCancelled)
        #expect(actual.status == expectedStatus)
    }

    @Test("A released vendor's changes sequence ends")
    func changesEndOnRelease() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        let expected: [String] = []

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            var sut: OFREPVendor? = OFREPVendor(baseURL: baseURL)
            let changes = try #require(sut).changes
            sut = nil
            var keys: [String] = []
            for try await key in changes {
                keys.append(key)
            }
            return keys
        }

        #expect(actual == expected)
    }
}
