// Each test is self-contained: it stubs its own mocks and registers them in its own test
// container, so it can be copied into another file and still run. Nothing here is shared but the
// imports and the fixture file, Fixtures/frontend-response.json, the body of a Frontend API
// response as Unleash sends it.
//
// Tests of the vendor's mapping stub MockUnleashService. Tests of the SDK path opt into the real
// client with `Container.unleashService.useProduction()` and answer its requests with
// MockUnleashPollerSession, which calls the SDK's completion handler before it returns, so every
// fetch has stored its toggles and sent its changes when the start work ends.
//
// No test sleeps. The SDK polls on its own timer, so these configurations poll never (a refresh
// interval of zero), and a test fetches again by running the start work again.

#if canImport(UnleashProxyClientSwift)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation
import Mockable
import Synchronization
import Testing
@testable import UnleashExample
import UnleashProxyClientSwift

@Suite("UnleashVendor", .timeLimit(.minutes(1)))
struct UnleashVendorTests {
    private enum CheckoutLayout: String, Codable, FlagValueConvertible {
        case control, singlePage, stepped
    }

    @Test("An enabled toggle and a variant resolve from a recorded Frontend API response through the SDK")
    func fixtureThroughSDK() async throws {
        let url = try #require(Bundle.module.url(forResource: "frontend-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: url)
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token", refreshInterval: .zero)
        let response = try #require(HTTPURLResponse(url: frontendURL, statusCode: 200, httpVersion: nil, headerFields: nil))
        let session = MockUnleashPollerSession()
        given(session).perform(.any, completionHandler: .any).willProduce { _, completion in
            completion(body, response, nil)
        }
        let expectedCheckout = FlagEvaluation(value: true, reason: .resolved(by: "unleash"))
        let expectedLayout = FlagEvaluation(value: CheckoutLayout.stepped, reason: .resolved(by: "unleash"))

        let actual = try await withTestContainer {
            Container.unleashService.useProduction()
            Container.unleashPollerSession.register { session }
            let vendor = UnleashVendor(configuration: configuration, name: "unleash")
            let sut = FlagClient(vendor: vendor)

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (
                checkout: sut.evaluation(of: FeatureFlag("new-checkout", default: false)),
                layout: sut.assignment(of: Experiment("checkout-layout", control: CheckoutLayout.control))
            )
        }

        #expect(actual.checkout == expectedCheckout)
        #expect(actual.layout == expectedLayout)
    }

    @Test("A fetch that changes toggles emits each changed name on changes, sorted, removals included, and leaves unchanged ones out")
    func changedTogglesEmit() async throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token", refreshInterval: .zero)
        let response = try #require(HTTPURLResponse(url: frontendURL, statusCode: 200, httpVersion: nil, headerFields: nil))
        let first = Data(#"""
            {"toggles": [
                {"name": "new-checkout", "enabled": false},
                {"name": "theme", "enabled": true}
            ]}
            """#.utf8)
        let second = Data(#"""
            {"toggles": [
                {"name": "new-checkout", "enabled": true},
                {"name": "theme", "enabled": true},
                {"name": "checkout-layout", "enabled": true, "variant": {"name": "stepped", "enabled": true}}
            ]}
            """#.utf8)
        let third = Data(#"""
            {"toggles": [
                {"name": "new-checkout", "enabled": true},
                {"name": "checkout-layout", "enabled": true, "variant": {"name": "stepped", "enabled": true}}
            ]}
            """#.utf8)
        let bodies = Mutex([first, second, third])
        let session = MockUnleashPollerSession()
        given(session).perform(.any, completionHandler: .any).willProduce { _, completion in
            completion(bodies.withLock { $0.removeFirst() }, response, nil)
        }
        let expected: [String?] = ["checkout-layout", "new-checkout", "theme"]

        let actual = try await withTestContainer {
            Container.unleashService.useProduction()
            Container.unleashPollerSession.register { session }
            let sut = UnleashVendor(configuration: configuration)
            // Released early, the vendor would end `changes` before the last name is read.
            // withExtendedLifetime has no async body here, so it runs empty once the reads are done.
            defer { withExtendedLifetime(sut) {} }

            try await sut.start(for: EvaluationContext()).execute()
            var changes = sut.changes.makeAsyncIterator()
            try await sut.start(for: EvaluationContext()).execute()
            let afterSecond = [try await changes.next(), try await changes.next()]
            try await sut.start(for: EvaluationContext()).execute()
            return afterSecond + [try await changes.next()]
        }

        #expect(actual == expected)
    }

    @Test("Starting requests the toggles with the context's targeting key as userId and its attributes as properties")
    func requestCarriesContext() async throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token", refreshInterval: .zero)
        let response = try #require(HTTPURLResponse(url: frontendURL, statusCode: 200, httpVersion: nil, headerFields: nil))
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: ["plan": .string("pro"), "seats": .int(3), "nickname": .null]
        )
        let requests = Mutex<[URLRequest]>([])
        let session = MockUnleashPollerSession()
        given(session).perform(.any, completionHandler: .any).willProduce { request, completion in
            requests.withLock { $0.append(request) }
            completion(Data(#"{"toggles": []}"#.utf8), response, nil)
        }
        let expectedQuery: [String: String] = [
            "userId": "user-1",
            "properties[plan]": "pro",
            "properties[seats]": "3",
            "appName": "unleash-swift-client",
            "environment": "default"
        ]
        let expectedAuthorization: String? = "frontend-token"

        try await withTestContainer {
            Container.unleashService.useProduction()
            Container.unleashPollerSession.register { session }
            let sut = UnleashVendor(configuration: configuration)

            try await sut.start(for: context).execute()
        }

        let request = try #require(requests.withLock { $0.first })
        let url = try #require(request.url)
        let queryItems = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        // The SDK adds a random sessionId to every context; it says nothing of the vendor's.
        let actualQuery = Dictionary(
            uniqueKeysWithValues: queryItems.filter { $0.name != "sessionId" }.map { ($0.name, $0.value ?? "") }
        )
        #expect(actualQuery == expectedQuery)
        #expect(request.value(forHTTPHeaderField: "Authorization") == expectedAuthorization)
    }

    @Test("A fetch answered with HTTP 500 fails the start work with PollerError.network and keeps the toggles of the last good fetch")
    func serverErrorKeepsLastToggles() async throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token", refreshInterval: .zero)
        let ok = try #require(HTTPURLResponse(url: frontendURL, statusCode: 200, httpVersion: nil, headerFields: nil))
        let failure = try #require(HTTPURLResponse(url: frontendURL, statusCode: 500, httpVersion: nil, headerFields: nil))
        let body = Data(#"{"toggles": [{"name": "new-checkout", "enabled": true}]}"#.utf8)
        let responses = Mutex([ok, failure])
        let session = MockUnleashPollerSession()
        given(session).perform(.any, completionHandler: .any).willProduce { _, completion in
            completion(body, responses.withLock { $0.removeFirst() }, nil)
        }
        let expectedError = PollerError.network
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "UnleashVendor"))

        let actual = try await withTestContainer {
            Container.unleashService.useProduction()
            Container.unleashPollerSession.register { session }
            let vendor = UnleashVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext()).execute()

            await #expect(throws: expectedError) {
                try await vendor.start(for: EvaluationContext()).execute()
            }
            return sut.evaluation(of: FeatureFlag("new-checkout", default: false))
        }

        #expect(actual == expected)
    }

    @Test("A fetch that fails in transport fails the start work with PollerError.noResponse, and flags keep their defaults")
    func transportErrorThrowsNoResponse() async throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token", refreshInterval: .zero)
        let session = MockUnleashPollerSession()
        given(session).perform(.any, completionHandler: .any).willProduce { _, completion in
            completion(nil, nil, URLError(.notConnectedToInternet))
        }
        let expectedError = PollerError.noResponse
        let expected = FlagEvaluation(value: false, reason: .default)

        let actual = await withTestContainer {
            Container.unleashService.useProduction()
            Container.unleashPollerSession.register { session }
            let vendor = UnleashVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            await #expect(throws: expectedError) {
                try await vendor.start(for: EvaluationContext()).execute()
            }
            return sut.evaluation(of: FeatureFlag("new-checkout", default: false))
        }

        #expect(actual == expected)
    }

    @Test("A released vendor's changes ends")
    func releasedVendorEndsChanges() async throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token", refreshInterval: .zero)
        let session = MockUnleashPollerSession()
        let expected: String? = nil

        let actual = try await withTestContainer {
            Container.unleashService.useProduction()
            Container.unleashPollerSession.register { session }
            var changes = UnleashVendor(configuration: configuration).changes.makeAsyncIterator()

            return try await changes.next()
        }

        #expect(actual == expected)
    }

    @Test("A start hands the service the configuration the vendor was made with")
    func configurationReachesService() async throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let expected = try UnleashConfiguration(
            frontendURL: frontendURL,
            clientKey: "frontend-token",
            appName: "checkout",
            environment: "staging",
            refreshInterval: .seconds(30)
        )
        let service = MockUnleashService()
        given(service).updateContext(userId: .any, properties: .any, configuration: .any).willProduce { _, _, _ in
            DeferredTask {}.eraseToAnyUnitOfWork()
        }

        try await withTestContainer {
            Container.unleashService.register { service }
            let sut = UnleashVendor(configuration: expected)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
        }

        verify(service).updateContext(userId: .any, properties: .any, configuration: .value(expected)).called(.once)
    }

    @Test("A toggle resolves to its enabled variant's name, else to whether it is enabled")
    func toggleValues() throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token")
        let toggles: [String: Toggle] = [
            "no-variant": Toggle(name: "no-variant", enabled: true),
            "disabled-variant": Toggle(
                name: "disabled-variant",
                enabled: true,
                variant: Variant(name: "disabled", enabled: false, featureEnabled: true)
            ),
            "off": Toggle(name: "off", enabled: false, variant: Variant(name: "disabled", enabled: false, featureEnabled: false)),
            "split": Toggle(
                name: "split",
                enabled: true,
                variant: Variant(name: "blue", enabled: true, featureEnabled: true, payload: Payload(type: "json", value: "{}"))
            )
        ]
        let service = MockUnleashService()
        given(service).toggles.willReturn(toggles)
        let context = EvaluationContext(targetingKey: "ignored")
        let expected: [FlagValue?] = [.bool(true), .bool(true), .bool(false), .string("blue")]

        let actual = withTestContainer {
            Container.unleashService.register { service }
            let sut = UnleashVendor(configuration: configuration)
            return ["no-variant", "disabled-variant", "off", "split"].map { sut.resolve($0, in: context) }
        }

        #expect(actual == expected)
    }

    @Test("A toggle absent from the last fetch resolves to nil, so a client asks its next vendor, then the default")
    func absentToggleFallsThrough() throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token")
        let service = MockUnleashService()
        given(service).toggles.willReturn(["new-checkout": Toggle(name: "new-checkout", enabled: true)])
        let expectedResolved: FlagValue? = nil
        let expectedNext = FlagEvaluation(value: true, reason: .resolved(by: "bundled"))
        let expectedDefault = FlagEvaluation(value: false, reason: .default)

        let actual = withTestContainer {
            Container.unleashService.register { service }
            let vendor = UnleashVendor(configuration: configuration)
            let sut = FlagClient(vendors: [vendor, StaticVendor(["retired": .bool(true)], name: "bundled")])
            return (
                resolved: vendor.resolve("retired", in: EvaluationContext()),
                next: sut.evaluation(of: FeatureFlag("retired", default: false)),
                fallback: sut.evaluation(of: FeatureFlag("unknown", default: false))
            )
        }

        #expect(actual.resolved == expectedResolved)
        #expect(actual.next == expectedNext)
        #expect(actual.fallback == expectedDefault)
    }

    @Test("Starting sends the context's targeting key as the user ID and its attributes as properties")
    func contextReachesSDK() async throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token")
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: [
                "plan": .string("pro"),
                "seats": .int(3),
                "beta": .bool(true),
                "ratio": .double(0.25),
                "tags": .list([.string("a"), .string("b")]),
                "limits": .structure(["b": .int(2), "a": .int(1)]),
                "nickname": .null
            ]
        )
        let service = MockUnleashService()
        given(service).updateContext(userId: .any, properties: .any, configuration: .any).willProduce { _, _, _ in
            DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expectedUserId: String? = "user-1"
        let expectedProperties: [String: String] = [
            "plan": "pro",
            "seats": "3",
            "beta": "true",
            "ratio": "0.25",
            "tags": #"["a","b"]"#,
            "limits": #"{"a":1,"b":2}"#
        ]

        try await withTestContainer {
            Container.unleashService.register { service }
            let sut = UnleashVendor(configuration: configuration)

            try await sut.start(for: context).execute()
        }

        verify(service).updateContext(userId: .value(expectedUserId), properties: .value(expectedProperties), configuration: .any).called(.once)
    }

    @Test("Starting for an anonymous context sends no user ID and no properties")
    func anonymousContext() async throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token")
        let service = MockUnleashService()
        given(service).updateContext(userId: .any, properties: .any, configuration: .any).willProduce { _, _, _ in
            DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expectedUserId: String? = nil
        let expectedProperties: [String: String] = [:]

        try await withTestContainer {
            Container.unleashService.register { service }
            let sut = UnleashVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext()).execute()
        }

        verify(service).updateContext(userId: .value(expectedUserId), properties: .value(expectedProperties), configuration: .any).called(.once)
    }

    @Test("Starting sends nothing to the SDK until the work runs")
    func startIsLazy() throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token")
        let service = MockUnleashService()

        withTestContainer {
            Container.unleashService.register { service }
            let sut = UnleashVendor(configuration: configuration)

            _ = sut.start(for: EvaluationContext(targetingKey: "user-1"))
        }

        verify(service).updateContext(userId: .any, properties: .any, configuration: .any).called(.never)
    }

    @Test("A failed first fetch fails the start work with the SDK's error")
    func failedFetchThrows() async throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token")
        let service = MockUnleashService()
        given(service).updateContext(userId: .any, properties: .any, configuration: .any).willProduce { _, _, _ in
            DeferredTask { throw PollerError.network }.eraseToAnyUnitOfWork()
        }

        await withTestContainer {
            Container.unleashService.register { service }
            let sut = UnleashVendor(configuration: configuration)

            await #expect(throws: PollerError.self) {
                try await sut.start(for: EvaluationContext()).execute()
            }
        }
    }

    @Test("A vendor made without a name is named UnleashVendor")
    func defaultName() throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let configuration = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token")
        let service = MockUnleashService()
        let expected = "UnleashVendor"

        let actual = withTestContainer {
            Container.unleashService.register { service }
            return UnleashVendor(configuration: configuration).name
        }

        #expect(actual == expected)
    }
}

@Suite("ToggleStorage")
struct ToggleStorageTests {
    @Test("Clearing keeps the toggles, so a reader between the SDK's clear and set never sees none")
    func clearKeepsToggles() {
        let sut = ToggleStorage()
        let expected: [String: Toggle] = ["new-checkout": Toggle(name: "new-checkout", enabled: true)]
        sut.set(values: expected)

        sut.clear()

        let actual = sut.toggles
        #expect(actual == expected)
    }
}

@Suite("UnleashConfiguration")
struct UnleashConfigurationTests {
    @Test("A Frontend API address with no scheme throws MissingURLScheme")
    func missingScheme() throws {
        let frontendURL = try #require(URL(string: "unleash.example.com/api/frontend"))

        #expect(throws: MissingURLScheme()) {
            try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token")
        }
    }

    @Test(
        "The refresh interval reaches the SDK as whole seconds, zero or less as zero",
        arguments: [
            (Duration.seconds(15), 15),
            (.milliseconds(1_500), 1),
            (.milliseconds(999), 0),
            (.zero, 0),
            (.seconds(-5), 0)
        ]
    )
    func refreshIntervalSeconds(interval: Duration, expected: Int) throws {
        let frontendURL = try #require(URL(string: "https://unleash.example.com/api/frontend"))
        let sut = try UnleashConfiguration(frontendURL: frontendURL, clientKey: "frontend-token", refreshInterval: interval)

        let actual = sut.refreshIntervalSeconds

        #expect(actual == expected)
    }
}

#endif
