// Each test is self-contained; see OFREPVendorTests.swift.
//
// No test sleeps. A test that counts what refreshes report makes its iterator over `changes`,
// which subscribes it, before refreshing; its last response changes only the "marker" key, so
// reading up to that key's last report shows everything the refreshes before reported. A test of
// two refreshes at once holds the first one's response behind a SingleValueSubject it sends
// itself.

import Afluent
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
import RESTService
import RESTServiceURLSession
import HTTPErrors
import HTTPTypes
import Mockable
import OFREPVendorModule
import Testing

@Suite("OFREPVendor: refreshing", .timeLimit(.minutes(1)))
struct OFREPVendorRefreshTests {
    @Test("A refresh reports each added, changed and removed key once, sorted, and no unchanged one")
    func reportsChangedKeys() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let first = Data(#"{"flags": [{"key": "limit", "value": 3}, {"key": "same", "value": true}, {"key": "gone", "value": 1}]}"#.utf8)
        let second = Data((
            #"{"flags": [{"key": "limit", "value": 4}, {"key": "same", "value": true}, "#
                + #"{"key": "added", "value": null}, {"key": "marker", "value": 0}]}"#
        ).utf8)
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: first, response: HTTPResponse(status: .ok), url: url) }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: second, response: HTTPResponse(status: .ok), url: url) }
            }
        let expected: [String] = ["gone", "limit", "same", "added", "gone", "limit", "marker"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            try await sut.refresh().execute()
            try await sut.refresh().execute()
            var reported = [String]()
            while let key = try await iterator.next() {
                reported.append(key)
                if key == "marker" { break }
            }
            return reported
        }

        #expect(actual == expected)
    }

    @Test("A refresh with the same evaluations, written differently, reports nothing")
    func identicalReportsNothing() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let first = Data(#"{"flags": [{"key": "limit", "value": 3}, {"key": "marker", "value": 0}]}"#.utf8)
        let same = Data(#"{"flags": [{"key": "marker", "value": 0, "reason": "STATIC"}, {"key": "limit", "value": 3.0, "variant": "x"}]}"#.utf8)
        let marked = Data(#"{"flags": [{"key": "limit", "value": 3}, {"key": "marker", "value": 1}]}"#.utf8)
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: first, response: HTTPResponse(status: .ok), url: url) }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: same, response: HTTPResponse(status: .ok), url: url) }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: marked, response: HTTPResponse(status: .ok), url: url) }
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
            try await sut.refresh().execute()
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

    @Test("A flag whose value becomes an error, or whose error becomes a value, is reported")
    func errorTransitionsReported() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let first = Data(#"{"flags": [{"key": "a", "value": 1}, {"key": "b", "errorCode": "GENERAL"}]}"#.utf8)
        let second = Data(#"{"flags": [{"key": "a", "errorCode": "GENERAL"}, {"key": "b", "value": 1}, {"key": "marker", "value": 0}]}"#.utf8)
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: first, response: HTTPResponse(status: .ok), url: url) }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: second, response: HTTPResponse(status: .ok), url: url) }
            }
        let expected: [String] = ["a", "b", "a", "b", "marker"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            try await sut.refresh().execute()
            try await sut.refresh().execute()
            var reported = [String]()
            while let key = try await iterator.next() {
                reported.append(key)
                if key == "marker" { break }
            }
            return reported
        }

        #expect(actual == expected)
    }

    @Test("The entity tag of the evaluations held goes out as If-None-Match, and none before there is one")
    func sendsETag() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let firstSent = SingleValueSubject<HTTPRequest>()
        let secondSent = SingleValueSubject<HTTPRequest>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, method, _, modify in
                DeferredTask {
                    try? firstSent.send(try await modify(HTTPRequest(method: method, url: url)))
                    return RESTServiceResponse(
                        data: Data(#"{"flags": []}"#.utf8),
                        response: HTTPResponse(status: .ok, headerFields: [.eTag: #""v1""#]),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, method, _, modify in
                DeferredTask {
                    try? secondSent.send(try await modify(HTTPRequest(method: method, url: url)))
                    return RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .notModified), url: url)
                }
            }
        let expectedFirst: String? = nil
        let expectedSecond: String? = #""v1""#

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            try await sut.refresh().execute()
            try await sut.refresh().execute()
            return (
                first: try await firstSent.execute().headerFields[.ifNoneMatch],
                second: try await secondSent.execute().headerFields[.ifNoneMatch]
            )
        }

        #expect(actual.first == expectedFirst)
        #expect(actual.second == expectedSecond)
    }

    @Test("A response without an entity tag, or with one that breaks ETag's grammar, leaves the next request unconditional",
          arguments: [nil, "v1", #"w/"v1""#])
    func missingETag(eTag: String?) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let thirdSent = SingleValueSubject<HTTPRequest>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(
                        data: Data(#"{"flags": []}"#.utf8),
                        response: HTTPResponse(status: .ok, headerFields: [.eTag: #""v1""#]),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                var fields = HTTPFields()
                fields[.eTag] = eTag
                let headerFields = fields
                return DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok, headerFields: headerFields), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, method, _, modify in
                DeferredTask {
                    try? thirdSent.send(try await modify(HTTPRequest(method: method, url: url)))
                    return RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expected: String? = nil

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            try await sut.refresh().execute()
            try await sut.refresh().execute()
            try await sut.refresh().execute()
            return try await thirdSent.execute().headerFields[.ifNoneMatch]
        }

        #expect(actual == expected)
    }

    @Test("A 304 Not Modified keeps the cached values, reports nothing and leaves the vendor ready")
    func notModifiedKeepsCache() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let first = Data(#"{"flags": [{"key": "limit", "value": 3}, {"key": "marker", "value": 0}]}"#.utf8)
        let marked = Data(#"{"flags": [{"key": "limit", "value": 3}, {"key": "marker", "value": 1}]}"#.utf8)
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: first, response: HTTPResponse(status: .ok, headerFields: [.eTag: #""v1""#]), url: url) }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(), response: HTTPResponse(status: .notModified, headerFields: [.eTag: #""v1""#]), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: marked, response: HTTPResponse(status: .ok), url: url) }
            }
        let expectedValue: FlagValue? = .int(3)
        let expectedStatus = OFREPVendor.Status.ready
        let expectedChanges: [String] = ["limit", "marker", "marker"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            var iterator = sut.changes.makeAsyncIterator()

            try await sut.refresh().execute()
            try await sut.refresh().execute()
            let value = try sut.resolve("limit", in: EvaluationContext())
            let status = sut.status
            try await sut.refresh().execute()
            var reported = [String]()
            var markers = 0
            while let key = try await iterator.next() {
                reported.append(key)
                if key == "marker" { markers += 1 }
                if markers == 2 { break }
            }
            return (value: value, status: status, changes: reported)
        }

        #expect(actual.value == expectedValue)
        #expect(actual.status == expectedStatus)
        #expect(actual.changes == expectedChanges)
    }

    @Test("A 304 after a failed refresh makes stale values ready again")
    func notModifiedAfterFailure() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "limit", "value": 3}]}"#.utf8),
                        response: HTTPResponse(status: .ok, headerFields: [.eTag: #""v1""#]),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask<RESTServiceResponse> {
                    throw try HTTPServerError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .serviceUnavailable),
                        data: Data(),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: Data(), response: HTTPResponse(status: .notModified), url: url) }
            }
        let expectedStale = OFREPVendor.Status.stale(.serverError)
        let expectedReady = OFREPVendor.Status.ready
        let expectedValue: FlagValue? = .int(3)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            try await sut.refresh().execute()
            _ = try? await sut.refresh().execute()
            let stale = sut.status
            try await sut.refresh().execute()
            return (stale: stale, ready: sut.status, value: try sut.resolve("limit", in: EvaluationContext()))
        }

        #expect(actual.stale == expectedStale)
        #expect(actual.ready == expectedReady)
        #expect(actual.value == expectedValue)
    }

    @Test("A 304 to a request that named no entity tag fails with unexpectedStatus")
    func notModifiedWithoutETag() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 3}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: Data(), response: HTTPResponse(status: .notModified), url: url) }
            }
        let expectedFailure: OFREPVendor.Failure? = .unexpectedStatus
        let expectedStatus = OFREPVendor.Status.stale(.unexpectedStatus)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            try await sut.refresh().execute()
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
    }

    @Test("A 304 before any evaluations fails with unexpectedStatus and leaves nothing to serve")
    func notModifiedFirst() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: Data(), response: HTTPResponse(status: .notModified), url: url) }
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

    @Test("A response that arrives after a newer one is dropped")
    func lateResponseDropped() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let firstSent = SingleValueSubject<Void>()
        let releaseFirst = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                try? firstSent.send()
                return DeferredTask {
                    try await releaseFirst.execute()
                    return RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "limit", "value": 1}]}"#.utf8),
                        response: HTTPResponse(status: .ok),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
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

            let late = Task { try await sut.refresh().execute() }
            try await firstSent.execute()
            try await sut.refresh().execute()
            try releaseFirst.send()
            try await late.value
            return try sut.resolve("limit", in: EvaluationContext())
        }

        #expect(actual == expected)
    }

    @Test("A dropped response that failed still fails its refresh, and leaves the newer values ready")
    func lateFailureThrows() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let firstSent = SingleValueSubject<Void>()
        let releaseFirst = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                try? firstSent.send()
                return DeferredTask<RESTServiceResponse> {
                    try await releaseFirst.execute()
                    throw try HTTPServerError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .badGateway),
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
        let expectedFailure: OFREPVendor.Failure? = .serverError
        let expectedStatus = OFREPVendor.Status.ready

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            let late = Task { try await sut.refresh().execute() }
            try await firstSent.execute()
            try await sut.refresh().execute()
            try releaseFirst.send()
            let failure: OFREPVendor.Failure?
            if case .failure(let error) = await late.result {
                failure = error as? OFREPVendor.Failure
            } else {
                failure = nil
            }
            return (failure: failure, status: sut.status)
        }

        #expect(actual.failure == expectedFailure)
        #expect(actual.status == expectedStatus)
    }

    @Test("Refreshing for a new context posts it, without the old entity tag, and the vendor reports it")
    func changeContext() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let secondSent = SingleValueSubject<HTTPRequest>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(
                        data: Data(#"{"flags": []}"#.utf8),
                        response: HTTPResponse(status: .ok, headerFields: [.eTag: #""v1""#]),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, method, _, modify in
                DeferredTask {
                    try? secondSent.send(try await modify(HTTPRequest(method: method, url: url)))
                    return RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let newContext = EvaluationContext(targetingKey: "user-2")
        let expectedIfNoneMatch: String? = nil
        let expectedBody: Data? = Data(#"{"context":{"targetingKey":"user-2"}}"#.utf8)
        let expectedContext = EvaluationContext(targetingKey: "user-2")

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: EvaluationContext(targetingKey: "user-1"))

            try await sut.refresh().execute()
            try await sut.refresh(for: newContext).execute()
            return (context: sut.context, ifNoneMatch: try await secondSent.execute().headerFields[.ifNoneMatch])
        }

        #expect(actual.context == expectedContext)
        #expect(actual.ifNoneMatch == expectedIfNoneMatch)
        verify(restService).request(.any, method: .any, body: .value(expectedBody), requestModifier: .any).called(.once)
    }

    @Test("Refreshing for the same context keeps the entity tag")
    func sameContextKeepsETag() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let secondSent = SingleValueSubject<HTTPRequest>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(
                        data: Data(#"{"flags": []}"#.utf8),
                        response: HTTPResponse(status: .ok, headerFields: [.eTag: #""v1""#]),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, method, _, modify in
                DeferredTask {
                    try? secondSent.send(try await modify(HTTPRequest(method: method, url: url)))
                    return RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .notModified), url: url)
                }
            }
        let context = EvaluationContext(targetingKey: "user-1")
        let expected: String? = #""v1""#

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: context)

            try await sut.refresh().execute()
            try await sut.refresh(for: context).execute()
            return try await secondSent.execute().headerFields[.ifNoneMatch]
        }

        #expect(actual == expected)
    }

    @Test("A new context's values replace the old ones; until they arrive, and if they fail, the old ones answer")
    func contextValues() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 1}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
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
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expectedStale: FlagValue? = .int(1)
        let expectedStaleStatus = OFREPVendor.Status.stale(.serverError)
        let expectedNew: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: EvaluationContext(targetingKey: "user-1"))

            try await sut.refresh().execute()
            _ = try? await sut.refresh(for: EvaluationContext(targetingKey: "user-2")).execute()
            let stale = try sut.resolve("limit", in: EvaluationContext())
            let staleStatus = sut.status
            try await sut.refresh().execute()
            return (stale: stale, staleStatus: staleStatus, new: try sut.resolve("limit", in: EvaluationContext()))
        }

        #expect(actual.stale == expectedStale)
        #expect(actual.staleStatus == expectedStaleStatus)
        #expect(actual.new == expectedNew)
    }

    @Test("A response for a context since replaced is dropped")
    func oldContextResponseDropped() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let firstSent = SingleValueSubject<Void>()
        let releaseFirst = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                try? firstSent.send()
                return DeferredTask {
                    try await releaseFirst.execute()
                    return RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "limit", "value": 1}]}"#.utf8),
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
        let expected = OFREPVendor.Status.failed(.serverError)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: EvaluationContext(targetingKey: "user-1"))

            let late = Task { try await sut.refresh().execute() }
            try await firstSent.execute()
            _ = try? await sut.refresh(for: EvaluationContext(targetingKey: "user-2")).execute()
            try releaseFirst.send()
            try await late.value
            return sut.status
        }

        #expect(actual == expected)
    }

    @Test("A response for a replaced context is dropped even while the new context's request is still out")
    func oldContextResponseDroppedBeforeNew() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let firstSent = SingleValueSubject<Void>()
        let releaseFirst = SingleValueSubject<Void>()
        let secondSent = SingleValueSubject<Void>()
        let releaseSecond = SingleValueSubject<Void>()
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                try? firstSent.send()
                return DeferredTask {
                    try await releaseFirst.execute()
                    return RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "limit", "value": 1}]}"#.utf8),
                        response: HTTPResponse(status: .ok),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                try? secondSent.send()
                return DeferredTask {
                    try await releaseSecond.execute()
                    return RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8),
                        response: HTTPResponse(status: .ok),
                        url: url
                    )
                }
            }
        let expectedBetween = OFREPVendor.Status.notLoaded
        let expectedAfter: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: EvaluationContext(targetingKey: "user-1"))

            let old = Task { try await sut.refresh().execute() }
            try await firstSent.execute()
            let new = Task { try await sut.refresh(for: EvaluationContext(targetingKey: "user-2")).execute() }
            try await secondSent.execute()
            try releaseFirst.send()
            try await old.value
            let between = sut.status
            try releaseSecond.send()
            try await new.value
            return (between: between, after: try sut.resolve("limit", in: EvaluationContext()))
        }

        #expect(actual.between == expectedBetween)
        #expect(actual.after == expectedAfter)
    }

    @Test("A refresh made but never run sends nothing")
    func lazy() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        let expectedContext = EvaluationContext(targetingKey: "user-1")

        let actual = withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: EvaluationContext(targetingKey: "user-1"))

            _ = sut.refresh()
            _ = sut.refresh(for: EvaluationContext(targetingKey: "user-2"))
            return sut.context
        }

        #expect(actual == expectedContext)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.never)
    }
}
