// Each test is self-contained: it stubs its own MockRESTService, registers it, a TestClock and a
// transport maker (which the client's configuration resolves when the vendor is made, and a mocked
// client never calls) in its own test container, and states its own expectations, so it can be
// copied into another file and still run. Nothing here is shared but the imports and the fixture file,
// Fixtures/bulk-response.json, a bulk evaluation as an OFREP server sends it.
//
// No test sleeps: each runs the vendor's refresh to completion itself. The mock never runs the
// request modifier the vendor passes, so a test of the header fields a request carries runs it in
// its stub and hands the result out through a SingleValueSubject, or runs the real client over a
// MockRESTServiceTransport and checks what reaches the transport.

import Afluent
import Clocks
import DependencyInjection
import ExperimentationServiceTestSupport
import FeatureFlags
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RESTService
import RESTServiceURLSession
import HTTPTypes
import Mockable
import OFREPVendorModule
import Testing

@Suite("OFREPVendor: resolving and requests", .timeLimit(.minutes(1)))
struct OFREPVendorTests {
    private struct Banner: Codable, Hashable, FlagValueConvertible {
        var title: String
        var priority: Int
        var tags: [String]
        var subtitle: String?
    }

    private enum CheckoutTest: String, Codable, FlagValueConvertible {
        case control, treatment
    }

    @Test("An OFREP vendor made without a name is named OFREPVendor")
    func defaultName() throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let expected = "OFREPVendor"

        let actual = withTestContainer {
            Container.RESTService.register { _ in MockRESTService() }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            return OFREPVendor(baseURL: baseURL).name
        }

        #expect(actual == expected)
    }

    @Test("An OFREP vendor made with a name has that name")
    func givenName() throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let expected = "remote"

        let actual = withTestContainer {
            Container.RESTService.register { _ in MockRESTService() }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            return OFREPVendor(baseURL: baseURL, name: "remote").name
        }

        #expect(actual == expected)
    }

    @Test("Typed flags and an experiment resolve from a recorded bulk response through a client", .tags(.fixture))
    func fixtureThroughClient() async throws {
        let url = try #require(Bundle.module.url(forResource: "bulk-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: url)
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: body, response: HTTPResponse(status: .ok), url: url) }
        }
        let expectedCheckout = FlagEvaluation(value: true, reason: .resolved(by: "remote"))
        let expectedLimit = FlagEvaluation(value: 3, reason: .resolved(by: "remote"))
        let expectedRatio = FlagEvaluation(value: 0.25, reason: .resolved(by: "remote"))
        let expectedTheme = FlagEvaluation(value: "dark", reason: .resolved(by: "remote"))
        let expectedBanner = FlagEvaluation(
            value: Banner(title: "Sale", priority: 2, tags: ["spring", "shoes"], subtitle: nil),
            reason: .resolved(by: "remote")
        )
        let expectedVariant = FlagEvaluation(value: CheckoutTest.treatment, reason: .resolved(by: "remote"))
        let expectedMismatch = FlagEvaluation(value: false, reason: .error(.vendorFailure))
        let expectedRetired = FlagEvaluation(value: "gone", reason: .default)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let vendor = OFREPVendor(baseURL: baseURL, name: "remote")
            let sut = FlagClient(vendor: vendor)
            try await vendor.refresh().execute()
            return (
                checkout: sut.evaluation(of: FeatureFlag("new-checkout", default: false)),
                limit: sut.evaluation(of: FeatureFlag("limit", default: 0)),
                ratio: sut.evaluation(of: FeatureFlag("ratio", default: 1.0)),
                theme: sut.evaluation(of: FeatureFlag("theme", default: "light")),
                banner: sut.evaluation(of: FeatureFlag("banner", default: Banner(title: "", priority: 0, tags: [], subtitle: nil))),
                variant: sut.assignment(of: Experiment("checkout-test", control: CheckoutTest.control)),
                mismatch: sut.evaluation(of: FeatureFlag("legacy-search", default: false)),
                retired: sut.evaluation(of: FeatureFlag("retired", default: "gone"))
            )
        }

        #expect(actual.checkout == expectedCheckout)
        #expect(actual.limit == expectedLimit)
        #expect(actual.ratio == expectedRatio)
        #expect(actual.theme == expectedTheme)
        #expect(actual.banner == expectedBanner)
        #expect(actual.variant == expectedVariant)
        #expect(actual.mismatch == expectedMismatch)
        #expect(actual.retired == expectedRetired)
    }

    @Test("A refresh posts the context as JSON to the bulk evaluation path under the base URL")
    func requestShape() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com/api"))
        let endpoint = try #require(URL(string: "https://flags.example.com/api/ofrep/v1/evaluate/flags"))
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro"), "seats": .int(3)])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url) }
        }
        let expectedBody: Data? = Data(#"{"context":{"plan":"pro","seats":3,"targetingKey":"user-1"}}"#.utf8)

        try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: context)

            try await sut.refresh().execute()
        }

        verify(restService).request(.value(endpoint), method: .value(.post), body: .value(expectedBody), requestModifier: .any).called(.once)
    }

    @Test("A base URL ending in a slash gives the same bulk evaluation path")
    func trailingSlash() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com/"))
        let endpoint = try #require(URL(string: "https://flags.example.com/ofrep/v1/evaluate/flags"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url) }
        }

        try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            try await sut.refresh().execute()
        }

        verify(restService).request(.value(endpoint), method: .value(.post), body: .any, requestModifier: .any).called(.once)
    }

    @Test("The client has no base URL or header fields of its own, and sends over a transport for the vendor's session")
    func clientConfiguration() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com/api"))
        let configured = SingleValueSubject<RESTServiceConfiguration>()
        let transported = SingleValueSubject<URLSession>()
        let transport = MockRESTServiceTransport()
        given(transport).send(.any, body: .any).willReturn(RESTServiceResponse(data: Data(), response: HTTPResponse(status: .ok), url: baseURL))
        let request = HTTPRequest(method: .get, scheme: "https", authority: "flags.example.com", path: "/api")
        let expectedSession = URLSession(configuration: .ephemeral)
        let expectedBaseURL: URL? = nil
        let expectedHeaderFields: HTTPFields = [:]

        let actual = try await withTestContainer {
            Container.RESTService.register { configuration in
                try? configured.send(configuration)
                return MockRESTService()
            }
            Container.RESTServiceURLSessionTransport.register {
                { session in
                    try? transported.send(session)
                    return transport
                }
            }
            Container.ofrepVendorSession.register { expectedSession }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            _ = OFREPVendor(baseURL: baseURL, headerFields: [.authorization: "Bearer key"])
            let configuration = try await configured.execute()
            // The configuration calls its transport maker on its first request, so the test sends one.
            _ = try await configuration.transport.send(request, body: nil)
            return (configuration: configuration, session: try await transported.execute())
        }

        #expect(actual.configuration.baseURL == expectedBaseURL)
        #expect(actual.configuration.headerFields == expectedHeaderFields)
        #expect(actual.session === expectedSession)
        verify(transport).send(.value(request), body: .value(nil)).called(.once)
    }

    @Test("A request reaches the transport for the endpoint carrying the vendor's header fields once, beside the ones a bulk evaluation sets")
    func vendorHeaderFields() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let endpoint = try #require(URL(string: "https://flags.example.com/ofrep/v1/evaluate/flags"))
        let transport = MockRESTServiceTransport()
        given(transport).send(.any, body: .any).willReturn(
            RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: endpoint)
        )
        let expectedAuthorization: [String] = ["Bearer key"]
        let expectedMediaType: [String] = ["application/json"]

        try await withTestContainer {
            Container.RESTService.useProduction()
            Container.RESTServiceLogger.useProduction()
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in transport } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, headerFields: [.authorization: "Bearer key"])

            try await sut.refresh().execute()
        }

        verify(transport).send(
            .matching { request in
                request.url == endpoint
                    && request.headerFields[values: .authorization] == expectedAuthorization
                    && request.headerFields[values: .contentType] == expectedMediaType
                    && request.headerFields[values: .accept] == expectedMediaType
            },
            body: .any
        ).called(.once)
    }

    @Test("A request reaches the transport with no User-Agent, so the session's own is sent")
    func noUserAgent() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let endpoint = try #require(URL(string: "https://flags.example.com/ofrep/v1/evaluate/flags"))
        let transport = MockRESTServiceTransport()
        given(transport).send(.any, body: .any).willReturn(
            RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: endpoint)
        )

        try await withTestContainer {
            Container.RESTService.useProduction()
            Container.RESTServiceLogger.useProduction()
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in transport } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            try await sut.refresh().execute()
        }

        verify(transport).send(
            .matching { request in request.url == endpoint && request.headerFields[.userAgent] == nil },
            body: .any
        ).called(.once)
    }

    @Test("The default session loads every request from the server, so a 304 reaches the vendor")
    func defaultSession() throws {
        let expected = URLRequest.CachePolicy.reloadIgnoringLocalCacheData

        let actual = withTestContainer {
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            return Container.ofrepVendorSession().configuration.requestCachePolicy
        }

        #expect(actual == expected)
    }

    @Test("A request sends JSON and asks for JSON, unconditionally while the vendor holds no entity tag")
    func requestFields() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let sent = SingleValueSubject<HTTPRequest>()
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, method, _, modify in
            DeferredTask {
                try? sent.send(try await modify(HTTPRequest(method: method, url: url)))
                return RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url)
            }
        }
        let expected: HTTPFields = [.contentType: "application/json", .accept: "application/json"]

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            try await sut.refresh().execute()
            return try await sent.execute().headerFields
        }

        #expect(actual == expected)
    }

    @Test("An anonymous context with no attributes posts an empty context")
    func anonymousContext() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url) }
        }
        let expectedBody: Data? = Data(#"{"context":{}}"#.utf8)

        try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)

            try await sut.refresh().execute()
        }

        verify(restService).request(.any, method: .any, body: .value(expectedBody), requestModifier: .any).called(.once)
    }

    @Test("The targeting key wins over an attribute of the same name")
    func targetingKeyWins() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["targetingKey": .string("other")])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url) }
        }
        let expectedBody: Data? = Data(#"{"context":{"targetingKey":"user-1"}}"#.utf8)

        try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: context)

            try await sut.refresh().execute()
        }

        verify(restService).request(.any, method: .any, body: .value(expectedBody), requestModifier: .any).called(.once)
    }

    @Test("Making a vendor sends nothing")
    func initSendsNothing() throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        let expected = OFREPVendor.Status.notLoaded

        let actual = withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            return OFREPVendor(baseURL: baseURL).status
        }

        #expect(actual == expected)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.never)
    }

    @Test("Before any refresh, resolving throws notReady and a client gives the default with vendorNotReady")
    func notLoaded() throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let expectedEvaluation = FlagEvaluation(value: 0, reason: .error(.vendorNotReady))
        let expectedResolved: Result<FlagValue?, VendorError> = .failure(.notReady)

        let actual = withTestContainer {
            Container.RESTService.register { _ in MockRESTService() }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let vendor = OFREPVendor(baseURL: baseURL)
            return (
                resolved: Result { () throws(VendorError) in try vendor.resolve("limit", in: EvaluationContext()) },
                evaluation: FlagClient(vendor: vendor).evaluation(of: FeatureFlag("limit", default: 0))
            )
        }

        #expect(actual.resolved == expectedResolved)
        #expect(actual.evaluation == expectedEvaluation)
    }

    @Test("Resolving in an empty context answers with the vendor's own context's values")
    func emptyContextIsOwn() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask {
                RESTServiceResponse(data: Data(#"{"flags": [{"key": "limit", "value": 3}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
            }
        }
        let expected: FlagValue? = .int(3)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL, context: EvaluationContext(targetingKey: "user-1"))
            try await sut.refresh().execute()
            return try sut.resolve("limit", in: EvaluationContext())
        }

        #expect(actual == expected)
        verify(restService).request(.any, method: .any, body: .any, requestModifier: .any).called(.once)
    }

    @Test("An empty flags array gives a ready vendor that knows no flag")
    func emptyFlags() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: Data(#"{"flags": []}"#.utf8), response: HTTPResponse(status: .ok), url: url) }
        }
        let expectedStatus = OFREPVendor.Status.ready
        let expectedValue: FlagValue? = nil

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            try await sut.refresh().execute()
            return (status: sut.status, value: try sut.resolve("limit", in: EvaluationContext()))
        }

        #expect(actual.status == expectedStatus)
        #expect(actual.value == expectedValue)
    }

    @Test("A flag the server doesn't know resolves to nil, so the next vendor answers")
    func flagNotFoundFallsThrough() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask {
                RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "errorCode": "FLAG_NOT_FOUND"}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let expectedValue: FlagValue? = nil
        let expectedEvaluation = FlagEvaluation(value: 5, reason: .resolved(by: "bundled"))

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let vendor = OFREPVendor(baseURL: baseURL)
            let sut = FlagClient(vendors: [vendor, StaticVendor(["limit": .int(5)], name: "bundled")])
            try await vendor.refresh().execute()
            return (value: try vendor.resolve("limit", in: EvaluationContext()), evaluation: sut.evaluation(of: FeatureFlag("limit", default: 0)))
        }

        #expect(actual.value == expectedValue)
        #expect(actual.evaluation == expectedEvaluation)
    }

    @Test("A flag the server answers with another error code throws VendorError.failed", arguments: [
        "TYPE_MISMATCH", "PARSE_ERROR", "TARGETING_KEY_MISSING", "INVALID_CONTEXT", "GENERAL"
    ])
    func flagErrorThrows(errorCode: String) async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let body = Data(#"{"flags": [{"key": "limit", "errorCode": "\#(errorCode)", "errorDetails": "no"}]}"#.utf8)
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: body, response: HTTPResponse(status: .ok), url: url) }
        }
        let expected = VendorError.failed

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            try await sut.refresh().execute()
            do throws(VendorError) {
                _ = try sut.resolve("limit", in: EvaluationContext())
                return VendorError?.none
            } catch {
                return error
            }
        }

        #expect(actual == expected)
    }

    @Test("An entry's error code decides it over a value beside it, and an empty error code doesn't")
    func errorCodeOverValue() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let body = Data(#"{"flags": [{"key": "a", "value": 1, "errorCode": "GENERAL"}, {"key": "b", "value": 2, "errorCode": ""}]}"#.utf8)
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask { RESTServiceResponse(data: body, response: HTTPResponse(status: .ok), url: url) }
        }
        let expectedA: Result<FlagValue?, VendorError> = .failure(.failed)
        let expectedB: Result<FlagValue?, VendorError> = .success(.int(2))

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            try await sut.refresh().execute()
            return (
                a: Result { () throws(VendorError) in try sut.resolve("a", in: EvaluationContext()) },
                b: Result { () throws(VendorError) in try sut.resolve("b", in: EvaluationContext()) }
            )
        }

        #expect(actual.a == expectedA)
        #expect(actual.b == expectedB)
    }

    @Test("A JSON null value resolves to null, not to an unknown flag")
    func nullValue() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask {
                RESTServiceResponse(data: Data(#"{"flags": [{"key": "banner", "value": null}]}"#.utf8), response: HTTPResponse(status: .ok), url: url)
            }
        }
        let expected: FlagValue? = .null

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            try await sut.refresh().execute()
            return try sut.resolve("banner", in: EvaluationContext())
        }

        #expect(actual == expected)
    }

    @Test("A key listed twice takes its last entry")
    func duplicateKey() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask {
                RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 1}, {"key": "limit", "value": 2}]}"#.utf8),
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
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            try await sut.refresh().execute()
            return try sut.resolve("limit", in: EvaluationContext())
        }

        #expect(actual == expected)
    }

    @Test("A 2xx status other than 200 is read as a bulk evaluation too")
    func otherSuccessStatus() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
            DeferredTask {
                RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": 1}]}"#.utf8),
                    response: HTTPResponse(status: HTTPResponse.Status(code: 299)),
                    url: url
                )
            }
        }
        let expected: FlagValue? = .int(1)

        let actual = try await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = OFREPVendor(baseURL: baseURL)
            try await sut.refresh().execute()
            return try sut.resolve("limit", in: EvaluationContext())
        }

        #expect(actual == expected)
    }
}
