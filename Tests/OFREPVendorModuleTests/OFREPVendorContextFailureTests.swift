// Each test is self-contained; see OFREPVendorTests.swift. Each stubs its own MockRESTService,
// which answers a context's requests in turn. Ages run on a TestClock the test advances.
//
// No test sleeps. A prepare for a context not fetched yet waits for its fetch, failed or not. A
// failed refetch reports nothing, so a test knows it has landed once a later resolve, past
// `maxAge` again, starts the next fetch: AfluentTesting's wait(until:) resolves on the real clock
// until it does.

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

@Suite("OFREPVendor: failed fetches for other contexts", .timeLimit(.minutes(1)))
struct OFREPVendorContextFailureTests {
    @Test("A context's failed refetch after maxAge keeps the values it had, and it is fetched again maxAge after that")
    func failedRefetchKeepsValues() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let clock = TestClock()
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let release = SingleValueSubject<Void>()
        let requests = Mutex(0)
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                requests.withLock { $0 += 1 }
                return DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                requests.withLock { $0 += 1 }
                return DeferredTask<RESTServiceResponse> {
                    throw try HTTPServerError(
                        request: HTTPRequest(method: .post, url: url),
                        response: HTTPResponse(status: .internalServerError),
                        data: Data(),
                        url: url
                    )
                }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                requests.withLock { $0 += 1 }
                // Held until the test has read the kept values, so this answer can't replace them.
                return DeferredTask {
                    try await release.execute()
                    return RESTServiceResponse(
                        data: Data(#"{"flags": [{"key": "limit", "value": 3}]}"#.utf8),
                        response: HTTPResponse(status: .ok),
                        url: url
                    )
                }
            }
        let expected: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL, contextCacheLimits: limits)
            await sut.prepare(for: context)
            await clock.advance(by: .seconds(30))
            _ = try sut.resolve("limit", in: context)

            await clock.advance(by: .seconds(30))
            @Sendable func thirdFetchStarted() -> Bool {
                _ = try? sut.resolve("limit", in: context)
                return requests.withLock { $0 } == 3
            }
            try await wait(until: thirdFetchStarted(), timeout: .seconds(10))
            let kept = try sut.resolve("limit", in: context)
            try release.send()
            return kept
        }

        #expect(actual == expected)
    }

    @Test("A context's first fetch that RESTService couldn't send throws failed, and it is fetched again only maxAge after that request")
    func transportFailureRefetchedAfterMaxAge() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let clock = TestClock()
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let restService = MockRESTService()
        given(restService)
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { _, _, _, _ in
                DeferredTask<RESTServiceResponse> { throw RESTServiceError.transportFailed(.notSent) }
            }
            .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask {
                    RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 2}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
                }
            }
        let expectedValue: FlagValue? = .int(2)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(clock) }
            let sut = OFREPVendor(baseURL: baseURL, contextCacheLimits: limits)

            await sut.prepare(for: context)
            let failed = Result { () throws(VendorError) in try sut.resolve("limit", in: context) }
            await clock.advance(by: .seconds(29))
            // A context whose fetch failed counts as fetched, so this neither waits nor fetches.
            await sut.prepare(for: context)
            let stillFailed = Result { () throws(VendorError) in try sut.resolve("limit", in: context) }
            await clock.advance(by: .seconds(1))
            var iterator = sut.changes.makeAsyncIterator()
            _ = try? sut.resolve("limit", in: context)
            _ = try await iterator.next()
            return (failed: failed, stillFailed: stillFailed, value: try sut.resolve("limit", in: context))
        }

        #expect(actual.failed == .failure(.failed))
        #expect(actual.stillFailed == .failure(.failed))
        #expect(actual.value == expectedValue)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(2)
    }

    @Test(
        "A context's first fetch refused (400 or 401) or answered with a body that isn't a bulk evaluation gives the caller the flag's default",
        arguments: [(400, ""), (401, ""), (200, "<html>Bad gateway</html>")]
    )
    func refusedOrMalformedFetch(status: Int, body: String) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-2")
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask {
                let response = HTTPResponse(status: HTTPResponse.Status(code: status))
                guard status < 400 else {
                    throw try HTTPClientError(request: HTTPRequest(method: .post, url: url), response: response, data: Data(), url: url)
                }
                return RESTServiceResponse(data: Data(body.utf8), response: response, url: url)
            }
        }
        let expectedEvaluation = FlagEvaluation(value: 3, reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let vendor = OFREPVendor(baseURL: baseURL)
            let sut = FlagClient(vendor: vendor)

            await sut.prepare(for: context)
            return (
                resolved: Result { () throws(VendorError) in try vendor.resolve("limit", in: context) },
                evaluation: sut.evaluation(of: FeatureFlag("limit", default: 3), in: context),
                status: vendor.status
            )
        }

        #expect(actual.resolved == .failure(.failed))
        #expect(actual.evaluation == expectedEvaluation)
        #expect(actual.status == .notLoaded)
    }
}
