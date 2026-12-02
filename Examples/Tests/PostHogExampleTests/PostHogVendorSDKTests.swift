// Tests of the SDK path: each opts into the real service with
// `Container.postHogService.useProduction()`, so a real PostHogSDK instance loads its flags, and
// answers its `/flags` requests with MockPostHogTransport, the seam the vendor's URL protocol sends
// them through. Fixtures/flags-response.json is a `/flags?v=2` response as PostHog sends it.
//
// The SDK's other requests (remote config at setup, events when it closes) go to the host as the
// SDK sends them, and the host is 127.0.0.1:9, where nothing listens, so they fail on this machine
// without reaching a network.
//
// Each test is self-contained: it builds its own mocks, so it can be copied into another file and
// still run. Each uses a project token of its own, as the SDK keeps a store on disk per token, and
// removes that store when it ends. The suite is serialized because the SDK's setup and close
// change a process-wide set of tokens under each instance's own lock. Each test ends once its
// vendor's changes have ended, which the service sends after it has closed the SDK.
//
// No test sleeps: the SDK calls a load's callback after its request, so a start's work ends once
// the flags are stored. The person-switch tests also hop to the main actor once, which runs after
// the listener calls the SDK queued on the main queue.

#if canImport(PostHog)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation
import Mockable
@testable import PostHog
@testable import PostHogExample
import Synchronization
import Testing

@Suite("PostHogVendor through the SDK", .serialized, .timeLimit(.minutes(1)))
struct PostHogVendorSDKTests {
    private enum CheckoutLayout: String, Codable, FlagValueConvertible {
        case control, singlePage = "single-page", stepped
    }

    private struct Banner: Codable, Equatable, FlagValueConvertible {
        let title: String
        let discount: Double
        let colors: [String]
    }

    @Test("A boolean flag and a multivariate flag resolve from a recorded /flags response through the SDK")
    func fixtureThroughSDK() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "flags-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let response = try #require(HTTPURLResponse(url: host, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { PostHogHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedCheckout = FlagEvaluation(value: true, reason: .resolved(by: "posthog"))
        let expectedLayout = FlagEvaluation(value: CheckoutLayout.stepped, reason: .resolved(by: "posthog"))
        let expectedDarkMode = FlagEvaluation(value: false, reason: .resolved(by: "posthog"))
        let expectedStatus = PostHogVendor.Status.ready

        let actual = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let vendor = PostHogVendor(configuration: configuration, name: "posthog")
            let sut = FlagClient(vendor: vendor)

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (
                checkout: sut.evaluation(of: FeatureFlag("new-checkout", default: false)),
                layout: sut.assignment(of: Experiment("checkout-layout", control: CheckoutLayout.control)),
                darkMode: sut.evaluation(of: FeatureFlag("dark-mode", default: true)),
                status: vendor.status,
                changes: vendor.changes
            )
        }
        // The vendor is gone: its changes end once its service has closed the SDK.
        for try await _ in actual.changes {}

        #expect(actual.checkout == expectedCheckout)
        #expect(actual.layout == expectedLayout)
        #expect(actual.darkMode == expectedDarkMode)
        #expect(actual.status == expectedStatus)
    }

    @Test("A flag's values, listened to before a first identified start, deliver the value the start loads")
    func valuesHearFirstLoad() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "flags-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let response = try #require(HTTPURLResponse(url: host, statusCode: 200, httpVersion: nil, headerFields: nil))
        // A first identified start loads twice: the SDK's identify starts a load of its own, and
        // the start's reload waits behind it. The transport holds the reload's request until the
        // identify's load has reached the listening consumer while the vendor still threw: the
        // fallback vendor behind PostHog is asked again only then (its first ask is the initial
        // value).
        let reloadHeld = SingleValueSubject<Void>()
        let requests = Mutex(0)
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { _ in
            let isReload = requests.withLock { count in
                count += 1
                return count > 1
            }
            return DeferredTask {
                if isReload {
                    try await reloadHeld.execute()
                }
                return PostHogHTTPResponse(response: response, body: body)
            }
            .eraseToAnyUnitOfWork()
        }
        let fallbackAsks = Mutex(0)
        let fallback = MockVendor()
        given(fallback)
            .name.willReturn("fallback")
            .changes.willReturn(AsyncStream<String> { $0.finish() }.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willProduce { _, _ in
                let asks = fallbackAsks.withLock { asks in
                    asks += 1
                    return asks
                }
                if asks == 2 {
                    try? reloadHeld.send()
                }
                return nil
            }
        let expectedBefore: Bool? = false
        let expectedLoaded: Bool? = true

        let actual = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let vendor = PostHogVendor(configuration: configuration)
            var values = FlagClient(vendors: [vendor, fallback]).values(of: FeatureFlag("new-checkout", default: false)).makeAsyncIterator()
            // The first element subscribes to the vendor's changes, so every key the start sends
            // after it is heard.
            let before = try await values.next()
            let starting = Task {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }

            let loaded = try await values.next()
            try await starting.value
            return (before: before, loaded: loaded, changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.before == expectedBefore)
        #expect(actual.loaded == expectedLoaded)
    }

    @Test("The transport sends, and its work runs, in the container the vendor was made in")
    func transportRunsInVendorContainer() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "flags-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let response = try #require(HTTPURLResponse(url: host, statusCode: 200, httpVersion: nil, headerFields: nil))
        // Each resolve of the transport's own factory, from inside `send` and inside its work:
        // whether it gave the transport the test registered. Outside any container it would crash.
        let resolves = Mutex<[Bool]>([])
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { _ in
            let sending = Container.postHogTransport() as? MockPostHogTransport === transport
            resolves.withLock { $0.append(sending) }
            return DeferredTask {
                let running = Container.postHogTransport() as? MockPostHogTransport === transport
                resolves.withLock { $0.append(running) }
                return PostHogHTTPResponse(response: response, body: body)
            }
            .eraseToAnyUnitOfWork()
        }
        let expectedAnyResolved = true
        let expectedAnyOutside = false

        let changes = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let sut = PostHogVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return sut.changes
        }
        for try await _ in changes {}

        let actual = resolves.withLock { $0 }
        #expect(!actual.isEmpty == expectedAnyResolved)
        #expect(actual.contains(false) == expectedAnyOutside)
    }

    @Test("A flag's JSON payload from a recorded /flags response reads as a Codable value, and a flag with none reads as nil")
    func payloadThroughSDK() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "flags-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let response = try #require(HTTPURLResponse(url: host, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { PostHogHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedBanner: Banner? = Banner(title: "Spring sale", discount: 0.2, colors: ["red", "gold"])
        let expectedNone: Banner? = nil

        let actual = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let sut = PostHogVendor(configuration: configuration)
            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()

            return (
                banner: try sut.payload(of: "spring-banner", as: Banner.self),
                none: try sut.payload(of: "new-checkout", as: Banner.self),
                changes: sut.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.banner == expectedBanner)
        #expect(actual.none == expectedNone)
    }

    @Test("Starting for a person sends their distinct ID and person properties to /flags, and the keys whose values change emit")
    func contextChangeRefetches() async throws {
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let response = try #require(HTTPURLResponse(url: host, statusCode: 200, httpVersion: nil, headerFields: nil))
        let anonymous = Data(#"""
            {"flags": {
                "new-checkout": {"key": "new-checkout", "enabled": false, "variant": null},
                "checkout-layout": {"key": "checkout-layout", "enabled": true, "variant": "control"},
                "theme": {"key": "theme", "enabled": true, "variant": null}
            }}
            """#.utf8)
        let identified = Data(#"""
            {"flags": {
                "new-checkout": {"key": "new-checkout", "enabled": true, "variant": null},
                "checkout-layout": {"key": "checkout-layout", "enabled": true, "variant": "stepped"},
                "theme": {"key": "theme", "enabled": true, "variant": null}
            }}
            """#.utf8)
        let requests = Mutex<[FlagsRequestBody]>([])
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { request in
            let sent = (request.httpBody).flatMap { try? JSONDecoder().decode(FlagsRequestBody.self, from: $0) }
            if let sent {
                requests.withLock { $0.append(sent) }
            }
            let body = sent?.distinctId == "user-1" ? identified : anonymous
            return DeferredTask { PostHogHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        // The first load's keys go out twice: as the keys it changed, from the SDK's listener on
        // the main thread, and as every key once the vendor answers, from the load's completion.
        // The two can interleave, so the keys are compared sorted. The SDK drops a queued listener
        // call once a newer load starts, so the test reads all six keys before it starts the
        // second load: that wait is the ordering point, and no listener call can go stale.
        let expectedFirstKeys: [String] = ["checkout-layout", "checkout-layout", "new-checkout", "new-checkout", "theme", "theme"]
        let expectedChangedKeys: [String?] = ["checkout-layout", "new-checkout"]
        let expectedLater: [String] = []
        let expectedLayout = FlagEvaluation(value: CheckoutLayout.stepped, reason: .resolved(by: "PostHogVendor"))
        let expectedDistinctId = "user-1"
        let expectedPlan: FlagValue? = .string("pro")

        let actual = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let vendor = PostHogVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            var changes = vendor.changes.makeAsyncIterator()
            try await vendor.start(for: EvaluationContext()).execute()
            var first: [String?] = []
            for _ in expectedFirstKeys {
                first.append(try await changes.next())
            }

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])).execute()
            return (
                first: first,
                changed: [try await changes.next(), try await changes.next()],
                layout: sut.assignment(of: Experiment("checkout-layout", control: CheckoutLayout.control)),
                changes: changes
            )
        }
        // The vendor is gone: what's left of its changes is anything a load sent beyond the keys it
        // changed, and then the end.
        var remaining = actual.changes
        var later: [String] = []
        while let key = try await remaining.next() {
            later.append(key)
        }

        #expect(actual.first.compactMap { $0 }.sorted() == expectedFirstKeys)
        #expect(actual.changed == expectedChangedKeys)
        #expect(later == expectedLater)
        #expect(actual.layout == expectedLayout)
        let lastRequest = try #require(requests.withLock { $0.last })
        #expect(lastRequest.distinctId == expectedDistinctId)
        #expect(lastRequest.personProperties?["plan"] == expectedPlan)
    }

    @Test("Switching from one identified person to another resets the SDK and loads the new person's flags")
    func switchingIdentifiedPerson() async throws {
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let response = try #require(HTTPURLResponse(url: host, statusCode: 200, httpVersion: nil, headerFields: nil))
        let requests = Mutex<[FlagsRequestBody]>([])
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { request in
            let sent = (request.httpBody).flatMap { try? JSONDecoder().decode(FlagsRequestBody.self, from: $0) }
            if let sent {
                requests.withLock { $0.append(sent) }
            }
            let variant = sent?.distinctId == "user-2" ? "single-page" : "stepped"
            let body = Data(#"{"flags": {"checkout-layout": {"key": "checkout-layout", "enabled": true, "variant": "\#(variant)"}}}"#.utf8)
            return DeferredTask { PostHogHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expected = FlagEvaluation(value: CheckoutLayout.singlePage, reason: .resolved(by: "PostHogVendor"))
        let expectedDistinctId: String? = "user-2"

        let actual = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let vendor = PostHogVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()

            try await vendor.start(for: EvaluationContext(targetingKey: "user-2")).execute()
            return (layout: sut.assignment(of: Experiment("checkout-layout", control: CheckoutLayout.control)), changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        let actualDistinctId = requests.withLock { $0.last?.distinctId }
        #expect(actual.layout == expected)
        #expect(actualDistinctId == expectedDistinctId)
    }

    @Test("After switching between identified people, a consumer that re-resolved mid-switch holds the new person's value for every flag")
    func switchingPersonRefreshesMidSwitchConsumers() async throws {
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let response = try #require(HTTPURLResponse(url: host, statusCode: 200, httpVersion: nil, headerFields: nil))
        // Every person has new-checkout on, so no load's diff names it; only checkout-layout
        // differs, and only between the anonymous person and user-2.
        let personA = Data(#"""
            {"flags": {
                "new-checkout": {"key": "new-checkout", "enabled": true, "variant": null},
                "checkout-layout": {"key": "checkout-layout", "enabled": true, "variant": "stepped"}
            }}
            """#.utf8)
        let anonymous = personA
        let personB = Data(#"""
            {"flags": {
                "new-checkout": {"key": "new-checkout", "enabled": true, "variant": null},
                "checkout-layout": {"key": "checkout-layout", "enabled": true, "variant": "single-page"}
            }}
            """#.utf8)
        // Switching resets the SDK, which drops its flags, then loads the new anonymous person's.
        // The transport holds that load's request until the consumers have re-resolved while the
        // SDK holds no flags.
        let switching = Mutex(false)
        let anonymousRequested = SingleValueSubject<Void>()
        let anonymousHeld = SingleValueSubject<Void>()
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { request in
            let sent = (request.httpBody).flatMap { try? JSONDecoder().decode(FlagsRequestBody.self, from: $0) }
            let isAnonymous = sent?.distinctId != "user-1" && sent?.distinctId != "user-2"
            let body = switch sent?.distinctId {
            case "user-1": personA
            case "user-2": personB
            default: anonymous
            }
            let holds = isAnonymous && switching.withLock { $0 }
            return DeferredTask {
                if holds {
                    try? anonymousRequested.send()
                    try await anonymousHeld.execute()
                }
                return PostHogHTTPResponse(response: response, body: body)
            }
            .eraseToAnyUnitOfWork()
        }
        // The fallback's changes make the consumers re-resolve when the test says.
        let fallbackChanges = PassthroughSubject<String>()
        let fallback = MockVendor()
        given(fallback)
            .name.willReturn("fallback")
            .changes.willReturn(fallbackChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(nil)
        let expectedBefore = (checkout: true, layout: CheckoutLayout.stepped)
        let expectedMidSwitch = (checkout: false, layout: CheckoutLayout.control)
        let expectedAfter = (checkout: true, layout: CheckoutLayout.singlePage)

        let actual = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let vendor = PostHogVendor(configuration: configuration)
            let sut = FlagClient(vendors: [vendor, fallback])
            var checkout = sut.values(of: FeatureFlag("new-checkout", default: false)).makeAsyncIterator()
            var layout = sut.values(of: FeatureFlag("checkout-layout", default: CheckoutLayout.control)).makeAsyncIterator()
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            // The SDK queues its flag listeners on the main queue before a load's callback ends the
            // start, and drops a call still queued when it resets. The main actor runs its jobs on
            // that queue in order, so this hop runs after user-1's listener call: an ordering
            // point, not a wait. Its later diffs then never name new-checkout.
            await MainActor.run {}
            // The first elements subscribe to every vendor's changes.
            let before = (checkout: try await checkout.next(), layout: try await layout.next())
            switching.withLock { $0 = true }
            let switchingPerson = Task {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-2")).execute()
            }
            try await anonymousRequested.execute()
            fallbackChanges.send("new-checkout")
            fallbackChanges.send("checkout-layout")
            let midSwitch = (checkout: try await checkout.next(), layout: try await layout.next())
            try anonymousHeld.send()

            try await switchingPerson.value
            let after = (checkout: try await checkout.next(), layout: try await layout.next())
            return (before: before, midSwitch: midSwitch, after: after, changes: vendor.changes)
        }
        fallbackChanges.send(completion: .finished)
        for try await _ in actual.changes {}

        #expect(actual.before.checkout == expectedBefore.checkout)
        #expect(actual.before.layout == expectedBefore.layout)
        #expect(actual.midSwitch.checkout == expectedMidSwitch.checkout)
        #expect(actual.midSwitch.layout == expectedMidSwitch.layout)
        #expect(actual.after.checkout == expectedAfter.checkout)
        #expect(actual.after.layout == expectedAfter.layout)
    }

    @Test("After switching between identified people, changes sends every key held before the switch or after the new person's load")
    func switchingPersonSendsChangedKeys() async throws {
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let response = try #require(HTTPURLResponse(url: host, statusCode: 200, httpVersion: nil, headerFields: nil))
        // user-2 changes checkout-layout, loses theme and gains dark-mode; new-checkout stays. The
        // anonymous person has user-1's flags, so no listener diff names new-checkout, and only
        // the re-send after the switch does.
        let personA = Data(#"""
            {"flags": {
                "new-checkout": {"key": "new-checkout", "enabled": true, "variant": null},
                "checkout-layout": {"key": "checkout-layout", "enabled": true, "variant": "stepped"},
                "theme": {"key": "theme", "enabled": true, "variant": null}
            }}
            """#.utf8)
        let anonymous = personA
        let personB = Data(#"""
            {"flags": {
                "new-checkout": {"key": "new-checkout", "enabled": true, "variant": null},
                "checkout-layout": {"key": "checkout-layout", "enabled": true, "variant": "single-page"},
                "dark-mode": {"key": "dark-mode", "enabled": true, "variant": null}
            }}
            """#.utf8)
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { request in
            let sent = (request.httpBody).flatMap { try? JSONDecoder().decode(FlagsRequestBody.self, from: $0) }
            let body = switch sent?.distinctId {
            case "user-1": personA
            case "user-2": personB
            default: anonymous
            }
            return DeferredTask { PostHogHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expected: Set<String> = ["checkout-layout", "dark-mode", "new-checkout", "theme"]

        let actual = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let vendor = PostHogVendor(configuration: configuration)
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            // The SDK queues its flag listeners on the main queue before a load's callback ends the
            // start, and drops a call still queued when it resets. The main actor runs its jobs on
            // that queue in order, so this hop runs after user-1's listener call: an ordering
            // point, not a wait.
            await MainActor.run {}
            let changes = vendor.changes.makeAsyncIterator()

            try await vendor.start(for: EvaluationContext(targetingKey: "user-2")).execute()
            return changes
        }
        // The vendor is gone: its changes hold every key the switch sent, and then end.
        var remaining = actual
        var sent: Set<String> = []
        while let key = try await remaining.next() {
            sent.insert(key)
        }

        #expect(sent == expected)
    }

    @Test(
        "A /flags response the SDK can't use fails the start with its reason, and flags get their defaults for a vendor failure",
        arguments: [
            (500, #"{"type": "server_error"}"#, PostHogVendor.Failure.serverError),
            (200, "<html>Service Unavailable</html>", .malformedResponse),
            (401, #"{"type": "authentication_error"}"#, .unauthorized),
            (400, #"{"type": "validation_error"}"#, .invalidContext),
            (429, #"{"type": "rate_limited"}"#, .rateLimited),
            (404, "Not Found", .unexpectedStatus)
        ]
    )
    func failedResponse(statusCode: Int, body: String, expectedFailure: PostHogVendor.Failure) async throws {
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let response = try #require(HTTPURLResponse(url: host, statusCode: statusCode, httpVersion: nil, headerFields: nil))
        let data = Data(body.utf8)
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { PostHogHTTPResponse(response: response, body: data) }.eraseToAnyUnitOfWork()
        }
        let expectedStatus = PostHogVendor.Status.failed(expectedFailure)
        let expected = FlagEvaluation(value: false, reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let vendor = PostHogVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (evaluation: sut.evaluation(of: FeatureFlag("new-checkout", default: false)), status: vendor.status, changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test("A /flags request that gets no response fails the start with unreachable")
    func transportFailure() async throws {
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let transport = MockPostHogTransport()
        // A refused connection, which the SDK doesn't retry.
        given(transport).send(.any).willProduce { _ in
            DeferredTask { throw URLError(.cannotConnectToHost) }.eraseToAnyUnitOfWork()
        }
        let expectedFailure = PostHogVendor.Failure.unreachable
        let expectedStatus = PostHogVendor.Status.failed(.unreachable)
        let expected = FlagEvaluation(value: false, reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let vendor = PostHogVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (evaluation: sut.evaluation(of: FeatureFlag("new-checkout", default: false)), status: vendor.status, changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test("A failed load after a good one leaves the vendor stale, answering with the flags the SDK still holds")
    func failureAfterLoadIsStale() async throws {
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let ok = try #require(HTTPURLResponse(url: host, statusCode: 200, httpVersion: nil, headerFields: nil))
        let failure = try #require(HTTPURLResponse(url: host, statusCode: 500, httpVersion: nil, headerFields: nil))
        let body = Data(#"{"flags": {"new-checkout": {"key": "new-checkout", "enabled": true, "variant": null}}}"#.utf8)
        // Identifying loads flags too, so the first start sends more than one request: PostHog
        // answers well until the test says otherwise.
        let failing = Mutex(false)
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { _ in
            let response = failing.withLock { $0 } ? failure : ok
            return DeferredTask { PostHogHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedFailure = PostHogVendor.Failure.serverError
        let expectedStatus = PostHogVendor.Status.stale(.serverError)
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "PostHogVendor"))

        let actual = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let vendor = PostHogVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            failing.withLock { $0 = true }

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (evaluation: sut.evaluation(of: FeatureFlag("new-checkout", default: false)), status: vendor.status, changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test("A flag absent from the response resolves to nil, so a client asks its next vendor, then the default")
    func absentFlagFallsThrough() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "flags-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let response = try #require(HTTPURLResponse(url: host, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockPostHogTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { PostHogHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedAbsent: FlagValue? = nil
        let expectedNext = FlagEvaluation(value: "bundled", reason: .resolved(by: "bundled"))
        let expectedDefault = FlagEvaluation(value: false, reason: .default)

        let actual = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            let vendor = PostHogVendor(configuration: configuration)
            let sut = FlagClient(vendors: [vendor, StaticVendor(["retired-banner": .string("bundled")], name: "bundled")])

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (
                absent: try vendor.resolve("unknown", in: EvaluationContext()),
                next: sut.evaluation(of: FeatureFlag("retired-banner", default: "default")),
                fallback: sut.evaluation(of: FeatureFlag("unknown", default: false)),
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.absent == expectedAbsent)
        #expect(actual.next == expectedNext)
        #expect(actual.fallback == expectedDefault)
    }

    @Test("A released vendor's changes ends")
    func releasedVendorEndsChanges() async throws {
        let projectToken = "phc_\(UUID().uuidString)"
        let host = try #require(URL(string: "http://127.0.0.1:9"))
        let configuration = try PostHogConfiguration(projectToken: projectToken, host: host)
        let store = applicationSupportDirectoryURL().appending(path: projectToken)
        defer { try? FileManager.default.removeItem(at: store) }
        let transport = MockPostHogTransport()
        let expected: String? = nil

        let actual = try await withTestContainer {
            Container.postHogService.useProduction()
            Container.postHogTransport.register { transport }
            var changes = PostHogVendor(configuration: configuration).changes.makeAsyncIterator()

            return try await changes.next()
        }

        #expect(actual == expected)
        verify(transport).send(.any).called(.never)
    }
}

/// The fields of a `/flags` request body these tests read.
private struct FlagsRequestBody: Decodable {
    let distinctId: String
    /// The person properties sent for flags, the SDK's own (`$lib`, `$os_name`, ...) among them.
    let personProperties: [String: FlagValue]?

    enum CodingKeys: String, CodingKey {
        case distinctId = "distinct_id"
        case personProperties = "person_properties"
    }
}
#endif
