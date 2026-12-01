// Tests of the SDK path: each opts into the real service with
// `Container.statsigService.useProduction()`, so a real StatsigClient loads its values, and answers
// its requests with MockStatsigTransport, the seam the vendor's URL protocol sends every request
// through. Fixtures/initialize-response.json is a `/v1/initialize` response as Statsig sends it,
// names hashed with djb2 as the SDK asks, less the `hashed_sdk_key_used` field, which the SDK
// checks against its key, as each test's key is a fresh one.
//
// Each test is self-contained: it builds its own mocks, so it can be copied into another file and
// still run. Each uses an SDK key of its own, as the SDK caches values and keeps unsent events per
// key. The suite is serialized because the SDK keeps process-wide state (its diagnostics, its print
// handler, its storage migration) that each client sets up and shuts down. Each test ends once its
// vendor's changes have ended, which the service sends after it has shut the client down.
//
// No test sleeps: the SDK calls a load's completion after its request, so a start's work ends once
// the values are stored. Refreshes run on a TestClock the test advances, past the deadline the
// latest load set, so the refresh runs whether or not the vendor's loop is asleep yet.

#if canImport(Statsig)
import Afluent
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
import Mockable
import Statsig
@testable import StatsigExample
import Synchronization
import Testing

@Suite("StatsigVendor through the SDK", .serialized, .timeLimit(.minutes(1)))
struct StatsigVendorSDKTests {
    private enum CheckoutLayout: String, Codable, FlagValueConvertible {
        case control, singlePage = "single-page", stepped
    }

    private struct StoreSettings: Codable, Equatable, FlagValueConvertible {
        let currency: String
        let taxRate: Double
        let regions: [String]
    }

    @Test("A gate, an experiment parameter and a dynamic config resolve from a recorded initialize response through the SDK")
    func fixtureThroughSDK() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "initialize-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { StatsigHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedCheckout = FlagEvaluation(value: true, reason: .resolved(by: "statsig"))
        let expectedDarkMode = FlagEvaluation(value: false, reason: .resolved(by: "statsig"))
        let expectedLayout = FlagEvaluation(value: CheckoutLayout.stepped, reason: .resolved(by: "statsig"))
        let expectedMaxItems = FlagEvaluation(value: 5, reason: .resolved(by: "statsig"))
        let expectedSettings = FlagEvaluation(
            value: StoreSettings(currency: "EUR", taxRate: 0.2, regions: ["eu", "uk"]),
            reason: .resolved(by: "statsig")
        )
        let expectedStatus = StatsigVendor.Status.ready

        let actual = try await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let vendor = StatsigVendor(configuration: configuration, name: "statsig")
            let sut = FlagClient(vendor: vendor)

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (
                checkout: sut.evaluation(of: FeatureFlag("new_checkout", default: false)),
                darkMode: sut.evaluation(of: FeatureFlag("dark_mode", default: true)),
                layout: sut.assignment(of: Experiment("checkout_layout.layout", control: CheckoutLayout.control)),
                maxItems: sut.evaluation(of: FeatureFlag("checkout_layout.max_items", default: 0)),
                settings: sut.evaluation(of: FeatureFlag(
                    "store_settings",
                    default: StoreSettings(currency: "USD", taxRate: 0, regions: [])
                )),
                status: vendor.status,
                changes: vendor.changes
            )
        }
        // The vendor is gone: its changes end once its service has shut the client down.
        for try await _ in actual.changes {}

        #expect(actual.checkout == expectedCheckout)
        #expect(actual.darkMode == expectedDarkMode)
        #expect(actual.layout == expectedLayout)
        #expect(actual.maxItems == expectedMaxItems)
        #expect(actual.settings == expectedSettings)
        #expect(actual.status == expectedStatus)
    }

    @Test("A gate or parameter missing from the response resolves to nil, so a client asks its next vendor, then the default")
    func absentGateFallsThrough() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "initialize-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { StatsigHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedAbsent: FlagValue? = nil
        let expectedAbsentParameter: FlagValue? = nil
        let expectedNext = FlagEvaluation(value: true, reason: .resolved(by: "bundled"))
        let expectedDefault = FlagEvaluation(value: false, reason: .default)

        let actual = try await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let vendor = StatsigVendor(configuration: configuration)
            let sut = FlagClient(vendors: [vendor, StaticVendor(["retired_gate": .bool(true)], name: "bundled")])

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (
                absent: try vendor.resolve("unknown_gate", in: EvaluationContext()),
                absentParameter: try vendor.resolve("checkout_layout.unknown_parameter", in: EvaluationContext()),
                next: sut.evaluation(of: FeatureFlag("retired_gate", default: false)),
                fallback: sut.evaluation(of: FeatureFlag("unknown_gate", default: false)),
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.absent == expectedAbsent)
        #expect(actual.absentParameter == expectedAbsentParameter)
        #expect(actual.next == expectedNext)
        #expect(actual.fallback == expectedDefault)
    }

    @Test("Advancing the clock past the refresh interval refreshes, and a gate the refresh changes emits its key on changes")
    func refreshEmitsChangedGate() async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)", refreshInterval: .seconds(60))
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        // new_checkout's djb2 hash, as the response names it.
        let closed = Data(#"""
            {"feature_gates": {"4222855429": {"name": "4222855429", "value": false, "rule_id": "default", "secondary_exposures": []}},
             "dynamic_configs": {}, "layer_configs": {}, "has_updates": true, "hash_used": "djb2", "time": 1764460800000}
            """#.utf8)
        let open = Data(#"""
            {"feature_gates": {"4222855429": {"name": "4222855429", "value": true, "rule_id": "rollout", "secondary_exposures": []}},
             "dynamic_configs": {}, "layer_configs": {}, "has_updates": true, "hash_used": "djb2", "time": 1764460860000}
            """#.utf8)
        // The first load gets the gate closed, every later one open. Event requests share the
        // transport, so only `/v1/initialize` requests count.
        let loads = Mutex(0)
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { request in
            let isLoad = request.url?.lastPathComponent == "initialize"
            let count = loads.withLock { loads in
                if isLoad {
                    loads += 1
                }
                return loads
            }
            let body = count > 1 ? open : closed
            return DeferredTask { StatsigHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let clock = TestClock()
        let checkout = FeatureFlag("new_checkout", default: false)
        // The first load's key goes out twice: as a key it changed, and as every key once the
        // vendor answers.
        let expectedFirst: [String?] = ["new_checkout", "new_checkout"]
        let expectedRefreshed: String? = "new_checkout"
        let expectedBefore = FlagEvaluation(value: false, reason: .resolved(by: "StatsigVendor"))
        let expectedAfter = FlagEvaluation(value: true, reason: .resolved(by: "StatsigVendor"))

        let actual = try await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(clock) }
            let vendor = StatsigVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            // Resolving the key before the load is how the vendor learns to follow it.
            _ = sut.evaluation(of: checkout)
            var changes = vendor.changes.makeAsyncIterator()
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            let first = [try await changes.next(), try await changes.next()]
            let before = sut.evaluation(of: checkout)
            let refreshing = Task { await vendor.run() }

            await clock.advance(by: .seconds(61))
            let refreshed = try await changes.next()
            refreshing.cancel()
            await refreshing.value
            return (
                first: first,
                before: before,
                refreshed: refreshed,
                after: sut.evaluation(of: checkout),
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.first == expectedFirst)
        #expect(actual.before == expectedBefore)
        #expect(actual.refreshed == expectedRefreshed)
        #expect(actual.after == expectedAfter)
    }

    @Test("A malformed response after a good load fails the start with malformedResponse, and the vendor stays stale, answering with its values")
    func malformedResponseKeepsValues() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "initialize-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let malformed = Data("<html>Service Unavailable</html>".utf8)
        // Statsig answers well until the test says otherwise.
        let failing = Mutex(false)
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { _ in
            let body = failing.withLock { $0 } ? malformed : body
            return DeferredTask { StatsigHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedFailure = StatsigVendor.Failure.malformedResponse
        let expectedStatus = StatsigVendor.Status.stale(.malformedResponse)
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StatsigVendor"))

        let actual = try await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let vendor = StatsigVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            failing.withLock { $0 = true }

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (evaluation: sut.evaluation(of: FeatureFlag("new_checkout", default: false)), status: vendor.status, changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test(
        "An initialize response the SDK can't use fails the first start with its reason, and flags get their defaults for a vendor failure",
        arguments: [
            (500, #"{"error": "internal"}"#, StatsigVendor.Failure.serverError),
            (200, "<html>Service Unavailable</html>", .malformedResponse),
            (401, #"{"error": "invalid key"}"#, .unauthorized),
            (403, #"{"error": "forbidden"}"#, .unauthorized),
            (429, #"{"error": "rate limited"}"#, .rateLimited),
            (404, "Not Found", .unexpectedStatus)
        ]
    )
    func failedResponse(statusCode: Int, body: String, expectedFailure: StatsigVendor.Failure) async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil))
        let data = Data(body.utf8)
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { StatsigHTTPResponse(response: response, body: data) }.eraseToAnyUnitOfWork()
        }
        let expectedStatus = StatsigVendor.Status.failed(expectedFailure)
        let expected = FlagEvaluation(value: false, reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let vendor = StatsigVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (evaluation: sut.evaluation(of: FeatureFlag("new_checkout", default: false)), status: vendor.status, changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test("An initialize request that gets no response fails the start with unreachable")
    func transportFailure() async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let transport = MockStatsigTransport()
        // Not connected, rather than a refused connection: the SDK answers any other URL error by
        // asking a DNS-over-HTTPS server for fallback hosts, over URLSession.shared, which would
        // reach the network.
        given(transport).send(.any).willProduce { _ in
            DeferredTask { throw URLError(.notConnectedToInternet) }.eraseToAnyUnitOfWork()
        }
        let expectedFailure = StatsigVendor.Failure.unreachable
        let expectedStatus = StatsigVendor.Status.failed(.unreachable)
        let expected = FlagEvaluation(value: false, reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let vendor = StatsigVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (evaluation: sut.evaluation(of: FeatureFlag("new_checkout", default: false)), status: vendor.status, changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test(
        "A request whose transport throws a cancellation of its own fails the start at once, as unreachable",
        arguments: [CancellationError() as any Error & Sendable, URLError(.cancelled)]
    )
    func transportCancellation(error: any Error & Sendable) async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { throw error }.eraseToAnyUnitOfWork()
        }
        // A request left unanswered would fail the start as timedOut, once the SDK's initialization
        // timeout passed.
        let expectedFailure = StatsigVendor.Failure.unreachable
        let expectedStatus = StatsigVendor.Status.failed(.unreachable)

        let actual = await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let sut = StatsigVendor(configuration: configuration)

            await #expect(throws: expectedFailure) {
                try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (status: sut.status, changes: sut.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.status == expectedStatus)
    }

    @Test("A flag's values, listened to before the first start, deliver the value the start loads")
    func valuesHearFirstLoad() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "initialize-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { StatsigHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let seen = Mutex<[Bool]>([])
        let listening = SingleValueSubject<Void>()
        let loaded = SingleValueSubject<Void>()
        let expectedSeen = [false, true]
        // The start's keys: the one it changed, then every key, as the vendor now answers.
        let expectedAnnounced: [String?] = ["new_checkout", "new_checkout"]

        let actual = try await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let vendor = StatsigVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            // The listener runs in a task this closure cancels and awaits, so it ends inside the
            // test container, before the vendor is released.
            let listener = Task {
                for try await value in sut.values(of: FeatureFlag("new_checkout", default: false)) {
                    seen.withLock { $0.append(value) }
                    // The first value comes after the listener subscribed to the vendor's changes
                    // and resolved the key, so it hears every key the start sends.
                    try? listening.send()
                    if value {
                        try? loaded.send()
                    }
                }
            }
            try await listening.execute()
            var changes = vendor.changes.makeAsyncIterator()

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            // Every key the start sends has gone out before the listener is cancelled.
            let announced = [try await changes.next(), try await changes.next()]
            try await loaded.execute()
            listener.cancel()
            _ = await listener.result
            return (seen: seen.withLock { $0 }, announced: announced, changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.seen == expectedSeen)
        #expect(actual.announced == expectedAnnounced)
    }

    @Test(
        "Switching users brings each values consumer to the new user's value, one that subscribed while the switch loaded included",
        arguments: [true, false]
    )
    func userSwitchReachesConsumers(secondUserPasses: Bool) async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        // new_checkout's djb2 hash, as the response names it.
        let open = Data(#"""
            {"feature_gates": {"4222855429": {"name": "4222855429", "value": true, "rule_id": "rollout", "secondary_exposures": []}},
             "dynamic_configs": {}, "layer_configs": {}, "has_updates": true, "hash_used": "djb2", "time": 1764460800000}
            """#.utf8)
        let closed = Data(#"""
            {"feature_gates": {"4222855429": {"name": "4222855429", "value": false, "rule_id": "default", "secondary_exposures": []}},
             "dynamic_configs": {}, "layer_configs": {}, "has_updates": true, "hash_used": "djb2", "time": 1764460860000}
            """#.utf8)
        // user-2's load waits until the test releases it. By then the SDK has moved its store to
        // user-2, for whom it holds no values yet, so a consumer that subscribes meanwhile gets the
        // default. The SDK's 3-second initialization timeout is far longer than the wait.
        let switching = SingleValueSubject<Void>()
        let release = SingleValueSubject<Void>()
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { request in
            let userID = request.httpBody.flatMap { try? JSONDecoder().decode(InitializeRequestBody.self, from: $0) }?.user.userID
            let isSecondUsersLoad = request.url?.lastPathComponent == "initialize" && userID == "user-2"
            let body = isSecondUsersLoad && !secondUserPasses ? closed : open
            return DeferredTask {
                if isSecondUsersLoad {
                    try? switching.send()
                    try await release.execute()
                }
                return StatsigHTTPResponse(response: response, body: body)
            }
            .eraseToAnyUnitOfWork()
        }
        let flag = FeatureFlag("new_checkout", default: false)
        let steadySeen = Mutex<[Bool]>([])
        let steadyListening = SingleValueSubject<Void>()
        let steadyReached = SingleValueSubject<Void>()
        let midSwitchSeen = Mutex<[Bool]>([])
        let midSwitchListening = SingleValueSubject<Void>()
        let midSwitchReached = SingleValueSubject<Void>()
        // user-1 passes. A consumer listening since then sees user-2's value once it differs; one
        // that subscribed mid-switch got the default, and sees user-2's value once it differs
        // from that.
        let expectedSteady = secondUserPasses ? [true] : [true, false]
        let expectedMidSwitch = secondUserPasses ? [false, true] : [false]
        // The listener's key when the value changed, then every key, after a switch.
        let expectedAnnounced: [String?] = secondUserPasses ? ["new_checkout"] : ["new_checkout", "new_checkout"]

        let actual = try await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let vendor = StatsigVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            // Both consumers run in tasks this closure cancels and awaits, so they end inside the
            // test container, before the vendor is released.
            let steady = Task {
                for try await value in sut.values(of: flag) {
                    steadySeen.withLock { $0.append(value) }
                    try? steadyListening.send()
                    if value == secondUserPasses {
                        try? steadyReached.send()
                    }
                }
            }
            try await steadyListening.execute()
            var changes = vendor.changes.makeAsyncIterator()
            let switched = Task {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-2")).execute()
            }
            try await switching.execute()
            let midSwitch = Task {
                for try await value in sut.values(of: flag) {
                    midSwitchSeen.withLock { $0.append(value) }
                    try? midSwitchListening.send()
                    if value == secondUserPasses {
                        try? midSwitchReached.send()
                    }
                }
            }
            try await midSwitchListening.execute()

            try release.send()
            try await switched.value
            // Every key the switch sends has gone out before the consumers are cancelled.
            var announced: [String?] = []
            for _ in expectedAnnounced {
                announced.append(try await changes.next())
            }
            try await steadyReached.execute()
            try await midSwitchReached.execute()
            steady.cancel()
            midSwitch.cancel()
            _ = await steady.result
            _ = await midSwitch.result
            return (
                steady: steadySeen.withLock { $0 },
                midSwitch: midSwitchSeen.withLock { $0 },
                announced: announced,
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.steady == expectedSteady)
        #expect(actual.midSwitch == expectedMidSwitch)
        #expect(actual.announced == expectedAnnounced)
    }

    @Test("A refresh that fails after a good load leaves the vendor stale, answering with the values it had")
    func failedRefreshStaysStale() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "initialize-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)", refreshInterval: .seconds(60))
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let malformed = Data("<html>Service Unavailable</html>".utf8)
        // The first load gets the values, every later one a body the SDK can't read. Event
        // requests share the transport, so only `/v1/initialize` requests count.
        let loads = Mutex(0)
        let refreshing = SingleValueSubject<Void>()
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { request in
            let isLoad = request.url?.lastPathComponent == "initialize"
            let count = loads.withLock { loads in
                if isLoad {
                    loads += 1
                }
                return loads
            }
            if isLoad, count > 1 {
                try? refreshing.send()
            }
            let data = count > 1 ? malformed : body
            return DeferredTask { StatsigHTTPResponse(response: response, body: data) }.eraseToAnyUnitOfWork()
        }
        let clock = TestClock()
        let expectedStatus = StatsigVendor.Status.stale(.malformedResponse)
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "StatsigVendor"))

        let actual = try await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(clock) }
            let vendor = StatsigVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            let running = Task { await vendor.run() }

            await clock.advance(by: .seconds(61))
            try await refreshing.execute()
            // run() waits out the refresh it began even once cancelled, so when it returns, the
            // refresh's status is recorded.
            running.cancel()
            await running.value
            return (
                evaluation: sut.evaluation(of: FeatureFlag("new_checkout", default: false)),
                status: vendor.status,
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test("Starting sends the context to /v1/initialize as a Statsig user")
    func contextReachesInitialize() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "initialize-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let users = Mutex<[InitializeRequestBody.User]>([])
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { request in
            if request.url?.lastPathComponent == "initialize",
               let sent = request.httpBody.flatMap({ try? JSONDecoder().decode(InitializeRequestBody.self, from: $0) }) {
                users.withLock { $0.append(sent.user) }
            }
            return DeferredTask { StatsigHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: [
                "email": .string("ada@example.com"),
                "country": .string("NZ"),
                "plan": .string("pro"),
                "seats": .int(3),
                "customIDs": .structure(["companyID": .string("acme")]),
                "nickname": .null
            ]
        )
        let expected = InitializeRequestBody.User(
            userID: "user-1",
            email: "ada@example.com",
            country: "NZ",
            custom: ["plan": .string("pro"), "seats": .int(3)],
            customIDs: ["companyID": "acme"]
        )

        let changes = try await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let sut = StatsigVendor(configuration: configuration)

            try await sut.start(for: context).execute()
            return sut.changes
        }
        for try await _ in changes {}

        let actual = users.withLock { $0.last }
        #expect(actual == expected)
    }

    @Test("The transport sends, and its work runs, in the container the vendor was made in")
    func transportRunsInVendorContainer() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "initialize-response", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        // Each resolve of the transport's own factory, from inside `send` and inside its work:
        // whether it gave the transport the test registered. Outside any container it would crash.
        let resolves = Mutex<[Bool]>([])
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { _ in
            let sending = Container.statsigTransport() as? MockStatsigTransport === transport
            resolves.withLock { $0.append(sending) }
            return DeferredTask {
                let running = Container.statsigTransport() as? MockStatsigTransport === transport
                resolves.withLock { $0.append(running) }
                return StatsigHTTPResponse(response: response, body: body)
            }
            .eraseToAnyUnitOfWork()
        }
        let expectedAnyResolved = true
        let expectedAnyOutside = false

        let changes = try await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let sut = StatsigVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return sut.changes
        }
        for try await _ in changes {}

        let actual = resolves.withLock { $0 }
        #expect(!actual.isEmpty == expectedAnyResolved)
        #expect(actual.contains(false) == expectedAnyOutside)
    }

    @Test("A released vendor's changes ends")
    func releasedVendorEndsChanges() async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-\(UUID().uuidString)")
        let transport = MockStatsigTransport()
        let expected: String? = nil

        let actual = try await withTestContainer {
            Container.statsigService.useProduction()
            Container.statsigTransport.register { transport }
            Container.statsigClock.register { AnyClock(TestClock()) }
            var changes = StatsigVendor(configuration: configuration).changes.makeAsyncIterator()

            return try await changes.next()
        }

        #expect(actual == expected)
        verify(transport).send(.any).called(.never)
    }
}

/// The fields of a `/v1/initialize` request body these tests read.
private struct InitializeRequestBody: Decodable {
    struct User: Decodable, Equatable {
        let userID: String?
        let email: String?
        let country: String?
        let custom: [String: FlagValue]?
        let customIDs: [String: String]?
    }

    let user: User
}
#endif
