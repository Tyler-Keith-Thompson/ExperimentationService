// Tests of the vendor's own mapping: each stubs MockStatsigService and registers it in its own test
// container, so it can be copied into another file and still run. The SDK isn't set up here;
// StatsigVendorSDKTests runs it.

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

@Suite("StatsigVendor", .timeLimit(.minutes(1)))
struct StatsigVendorTests {
    @Test("Starting sends the context to the SDK as a user, with the targeting key as its user ID")
    func contextReachesSDK() async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key")
        let users = Mutex<[String?]>([])
        let service = MockStatsigService()
        given(service).updateUser(.any, configuration: .any, events: .any).willProduce { user, _, _ in
            users.withLock { $0.append(user.userID) }
            return DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expected: [String?] = ["user-1"]

        try await withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let sut = StatsigVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
        }

        let actual = users.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A blank targeting key fails the start work with invalidContext and sends nothing to the SDK", arguments: ["", "  \n"])
    func blankTargetingKey(targetingKey: String) async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key")
        let service = MockStatsigService()
        let expected = StatsigVendor.Failure.invalidContext

        await withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let sut = StatsigVendor(configuration: configuration)

            await #expect(throws: expected) {
                try await sut.start(for: EvaluationContext(targetingKey: targetingKey)).execute()
            }
        }

        verify(service).updateUser(.any, configuration: .any, events: .any).called(.never)
    }

    @Test("A failed load fails the start work with the service's failure")
    func failedLoadThrows() async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key")
        let service = MockStatsigService()
        given(service).updateUser(.any, configuration: .any, events: .any).willProduce { _, _, _ in
            DeferredTask { throw StatsigVendor.Failure.serverError }.eraseToAnyUnitOfWork()
        }
        let expected = StatsigVendor.Failure.serverError

        await withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let sut = StatsigVendor(configuration: configuration)

            await #expect(throws: expected) {
                try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
        }
    }

    @Test("Starting sends nothing to the SDK until the work runs")
    func startIsLazy() throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key")
        let service = MockStatsigService()

        withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let sut = StatsigVendor(configuration: configuration)

            _ = sut.start(for: EvaluationContext(targetingKey: "user-1"))
        }

        verify(service).updateUser(.any, configuration: .any, events: .any).called(.never)
    }

    @Test("Resolving answers with the service's value, and throws the service's VendorError", arguments: [true, false])
    func resolveIsServices(answers: Bool) throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key")
        let service = MockStatsigService()
        if answers {
            given(service).resolve(.value("new_checkout")).willReturn(.bool(true))
        } else {
            given(service).resolve(.any).willThrow(VendorError.notReady)
        }
        let expected: Result<FlagValue?, VendorError> = answers ? .success(.bool(true)) : .failure(.notReady)

        let actual = withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(TestClock()) }
            let sut = StatsigVendor(configuration: configuration)
            return Result { () throws(VendorError) in try sut.resolve("new_checkout", in: EvaluationContext()) }
        }

        #expect(actual == expected)
    }

    @Test("Each time the latest load is the refresh interval old, the vendor refreshes")
    func runRefreshesOnInterval() async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key", refreshInterval: .seconds(30))
        let clock = TestClock()
        let refreshed = SingleValueSubject<Void>()
        let refreshTimes = Mutex<[TestClock<Duration>.Instant]>([])
        let service = MockStatsigService()
        given(service)
            .updateUser(.any, configuration: .any, events: .any).willProduce { _, _, events in
                DeferredTask {
                    events.began()
                    events.ended()
                }
                .eraseToAnyUnitOfWork()
            }
            .refresh(configuration: .any).willProduce { _ in
                DeferredTask {
                    refreshTimes.withLock { $0.append(clock.now) }
                    try? refreshed.send()
                }
                .eraseToAnyUnitOfWork()
            }
        // An interval after the start ended: the clock wakes the refresh at its deadline, or at the
        // advance's end when the refresh went to sleep after the advance began.
        let expected = clock.now.advanced(by: .seconds(30)) ... clock.now.advanced(by: .seconds(31))
        let expectedCount = 1

        try await withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(clock) }
            let sut = StatsigVendor(configuration: configuration)
            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            let refreshing = Task { await sut.run() }

            await clock.advance(by: .seconds(31))
            try await refreshed.execute()
            refreshing.cancel()
            await refreshing.value
        }

        let actual = refreshTimes.withLock { $0 }
        #expect(actual.count == expectedCount)
        #expect(actual.allSatisfy { expected.contains($0) })
    }

    @Test("A start still loading when the values come of age moves the refresh to an interval after it ends")
    func startInFlightDefersRefresh() async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key", refreshInterval: .seconds(30))
        let clock = TestClock()
        let starts = Mutex(0)
        let secondStartLoading = SingleValueSubject<Void>()
        let releaseSecondStart = SingleValueSubject<Void>()
        let refreshed = SingleValueSubject<Void>()
        let refreshTimes = Mutex<[TestClock<Duration>.Instant]>([])
        let service = MockStatsigService()
        given(service)
            .updateUser(.any, configuration: .any, events: .any).willProduce { _, _, events in
                let start = starts.withLock { starts in
                    starts += 1
                    return starts
                }
                return DeferredTask {
                    events.began()
                    defer { events.ended() }
                    if start == 2 {
                        try? secondStartLoading.send()
                        try await releaseSecondStart.execute()
                    }
                }
                .eraseToAnyUnitOfWork()
            }
            .refresh(configuration: .any).willProduce { _ in
                DeferredTask {
                    refreshTimes.withLock { $0.append(clock.now) }
                    try? refreshed.send()
                }
                .eraseToAnyUnitOfWork()
            }
        // The first start ends at 0 s and the second, still loading at the 30 s deadline, at 31 s.
        let expected = [clock.now.advanced(by: .seconds(61))]

        try await withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(clock) }
            let sut = StatsigVendor(configuration: configuration)
            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            let refreshing = Task { await sut.run() }
            let secondStart = Task {
                try await sut.start(for: EvaluationContext(targetingKey: "user-2")).execute()
            }
            try await secondStartLoading.execute()

            await clock.advance(by: .seconds(31))
            try releaseSecondStart.send()
            try await secondStart.value
            await clock.advance(by: .seconds(30))
            try await refreshed.execute()
            refreshing.cancel()
            await refreshing.value
        }

        let actual = refreshTimes.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("Run started before the first start waits for it to end, then refreshes an interval later, on a clock that doesn't wait")
    func runWaitsForFirstLoad() async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key", refreshInterval: .seconds(30))
        let clock = ImmediateClock()
        // The start ends only once the task running run() has begun.
        let running = SingleValueSubject<Void>()
        let refreshed = SingleValueSubject<Void>()
        let refreshTimes = Mutex<[ImmediateClock<Duration>.Instant]>([])
        let service = MockStatsigService()
        given(service)
            .updateUser(.any, configuration: .any, events: .any).willProduce { _, _, events in
                DeferredTask {
                    events.began()
                    defer { events.ended() }
                    try await running.execute()
                }
                .eraseToAnyUnitOfWork()
            }
            .refresh(configuration: .any).willProduce { _ in
                DeferredTask {
                    refreshTimes.withLock { $0.append(clock.now) }
                    try? refreshed.send()
                }
                .eraseToAnyUnitOfWork()
            }
        // Nothing moves the clock before the start ends, so the first refresh is an interval
        // after the clock's first instant. A clock that doesn't wait refreshes again at once,
        // until run() is cancelled; only the first counts.
        let expected = clock.now.advanced(by: .seconds(30))

        try await withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(clock) }
            let sut = StatsigVendor(configuration: configuration)
            let refreshing = Task {
                try? running.send()
                await sut.run()
            }

            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            try await refreshed.execute()
            refreshing.cancel()
            await refreshing.value
        }

        let actual = refreshTimes.withLock { $0.first }
        #expect(actual == expected)
    }

    @Test("A start whose load never runs leaves run() waiting for the first load, so it doesn't refresh an interval later")
    func startWithoutLoadIsNoLoad() async throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key", refreshInterval: .seconds(30))
        let clock = TestClock()
        let running = SingleValueSubject<Void>()
        let service = MockStatsigService()
        given(service)
            .updateUser(.any, configuration: .any, events: .any).willProduce { _, _, events in
                // Work cancelled before it runs throws CancellationError without loading, as the
                // service's does when its caller is cancelled before the load is queued.
                let load = DeferredTask {
                    events.began()
                    events.ended()
                }
                load.cancel()
                return load.eraseToAnyUnitOfWork()
            }
            .refresh(configuration: .any).willProduce { _ in DeferredTask {}.eraseToAnyUnitOfWork() }

        try await withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(clock) }
            let sut = StatsigVendor(configuration: configuration)
            let refreshing = Task {
                try? running.send()
                await sut.run()
            }
            try await running.execute()

            await #expect(throws: CancellationError.self) {
                try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            // Had the start counted as a load, run() would sleep until an interval after it, and
            // refresh once the clock passed that.
            await clock.advance(by: .seconds(31))
            refreshing.cancel()
            await refreshing.value
        }

        verify(service).refresh(configuration: .any).called(.never)
    }

    @Test("The vendor's status is the service's")
    func statusIsServices() throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key")
        let service = MockStatsigService()
        given(service).status.willReturn(.stale(.rateLimited))
        let expected = StatsigVendor.Status.stale(.rateLimited)

        let actual = withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(TestClock()) }
            return StatsigVendor(configuration: configuration).status
        }

        #expect(actual == expected)
    }

    @Test("A start and a refresh hand the service the configuration the vendor was made with")
    func configurationReachesService() async throws {
        let expected = try StatsigConfiguration(sdkKey: "client-key", refreshInterval: .seconds(90))
        let clock = TestClock()
        let refreshed = SingleValueSubject<Void>()
        let service = MockStatsigService()
        given(service)
            .updateUser(.any, configuration: .any, events: .any).willProduce { _, _, events in
                DeferredTask {
                    events.began()
                    events.ended()
                }
                .eraseToAnyUnitOfWork()
            }
            .refresh(configuration: .any).willProduce { _ in
                DeferredTask { try? refreshed.send() }.eraseToAnyUnitOfWork()
            }

        try await withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(clock) }
            let sut = StatsigVendor(configuration: expected)
            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            let refreshing = Task { await sut.run() }

            await clock.advance(by: .seconds(91))
            try await refreshed.execute()
            refreshing.cancel()
            await refreshing.value
        }

        verify(service).updateUser(.any, configuration: .value(expected), events: .any).called(.once)
        verify(service).refresh(configuration: .value(expected)).called(.once)
    }

    @Test("A vendor made without a name is named StatsigVendor")
    func defaultName() throws {
        let configuration = try StatsigConfiguration(sdkKey: "client-key")
        let service = MockStatsigService()
        let expected = "StatsigVendor"

        let actual = withTestContainer {
            Container.statsigService.register { service }
            Container.statsigClock.register { AnyClock(TestClock()) }
            return StatsigVendor(configuration: configuration).name
        }

        #expect(actual == expected)
    }
}

@Suite("StatsigConfiguration")
struct StatsigConfigurationTests {
    @Test("An empty or whitespace SDK key throws emptySDKKey", arguments: ["", " \t\n"])
    func emptySDKKey(sdkKey: String) {
        let expected = StatsigConfiguration.InvalidArgument.emptySDKKey

        #expect(throws: expected) {
            try StatsigConfiguration(sdkKey: sdkKey)
        }
    }

    @Test("A server secret key throws serverSecretKey")
    func serverSecretKey() {
        let expected = StatsigConfiguration.InvalidArgument.serverSecretKey

        #expect(throws: expected) {
            try StatsigConfiguration(sdkKey: "secret-key")
        }
    }

    @Test("A refresh interval of zero or less throws nonPositiveRefreshInterval", arguments: [Duration.zero, .seconds(-1)])
    func nonPositiveRefreshInterval(refreshInterval: Duration) {
        let expected = StatsigConfiguration.InvalidArgument.nonPositiveRefreshInterval

        #expect(throws: expected) {
            try StatsigConfiguration(sdkKey: "client-key", refreshInterval: refreshInterval)
        }
    }

    @Test("The shortest positive refresh interval is accepted")
    func shortestRefreshInterval() throws {
        let expected = Duration.nanoseconds(1)

        let actual = try StatsigConfiguration(sdkKey: "client-key", refreshInterval: expected).refreshInterval

        #expect(actual == expected)
    }

    @Test("An empty SDK key is reported before a non-positive refresh interval")
    func emptySDKKeyFirst() {
        let expected = StatsigConfiguration.InvalidArgument.emptySDKKey

        #expect(throws: expected) {
            try StatsigConfiguration(sdkKey: "", refreshInterval: .zero)
        }
    }

    @Test("The SDK's options load nothing at setup, send no diagnostics, and send through the session given")
    func statsigOptions() throws {
        let sut = try StatsigConfiguration(sdkKey: "client-key")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let actual = sut.statsigOptions(session: session)

        #expect(actual.initializeOffline)
        #expect(actual.disableDiagnostics)
        #expect(actual.disableCurrentVCLogging)
        #expect(actual.urlSession === session)
    }
}

@Suite("StatsigUser from an EvaluationContext")
struct StatsigUserMappingTests {
    @Test("The targeting key is the user ID, and the well-known text attributes fill their fields")
    func wellKnownFields() {
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: [
                "email": .string("ada@example.com"),
                "ip": .string("203.0.113.7"),
                "country": .string("NZ"),
                "locale": .string("en_NZ"),
                "appVersion": .string("2.1.0"),
                "userAgent": .string("ExampleApp/2.1.0")
            ]
        )
        let expected = [
            "user-1", "ada@example.com", "203.0.113.7", "NZ", "en_NZ", "2.1.0", "ExampleApp/2.1.0"
        ] as [String?]

        let sut = StatsigUser(context)

        let actual = [sut.userID, sut.email, sut.ip, sut.country, sut.locale, sut.appVersion, sut.userAgent]
        #expect(actual == expected)
        #expect(sut.custom?.isEmpty != false)
    }

    @Test("An empty context is an anonymous user with no fields")
    func emptyContext() {
        let expectedUserID: String? = nil
        let expectedCustomIDs: [String: String]? = nil

        let sut = StatsigUser(EvaluationContext())

        #expect(sut.userID == expectedUserID)
        #expect(sut.email == nil)
        #expect(sut.custom?.isEmpty != false)
        #expect(sut.customIDs == expectedCustomIDs)
    }

    @Test("Other attributes are custom fields: Booleans and text as is, numbers as Doubles, lists of text as lists, the rest as JSON text, no nulls")
    func customFields() throws {
        let context = EvaluationContext(attributes: [
            "beta": .bool(true),
            "plan": .string("pro"),
            "seats": .int(3),
            "score": .double(0.5),
            "tags": .list([.string("a"), .string("b")]),
            "mixed": .list([.string("a"), .int(1)]),
            "address": .structure(["city": .string("Wellington"), "code": .int(6011)]),
            "nickname": .null,
            "ratio": .double(.infinity)
        ])
        let expected: [String: FlagValue] = [
            "beta": .bool(true),
            "plan": .string("pro"),
            "seats": .int(3),
            "score": .double(0.5),
            "tags": .list([.string("a"), .string("b")]),
            "mixed": .string(#"["a",1]"#),
            "address": .string(#"{"city":"Wellington","code":6011}"#)
        ]

        let sut = StatsigUser(context)

        // Through JSON, as the SDK sends the fields, so each reads as the request carries it.
        let custom = try #require(sut.custom)
        let data = try JSONSerialization.data(withJSONObject: custom)
        let actual = try JSONDecoder().decode([String: FlagValue].self, from: data)
        #expect(actual == expected)
    }

    @Test("A well-known attribute that isn't text is a custom field instead")
    func wellKnownNotText() throws {
        let context = EvaluationContext(attributes: ["country": .int(64)])
        let expectedCountry: String? = nil
        let expectedCustom: Double? = 64

        let sut = StatsigUser(context)

        #expect(sut.country == expectedCountry)
        #expect(sut.custom?["country"] as? Double == expectedCustom)
    }

    @Test("A customIDs structure gives the custom IDs from its text members; anything else under that name is a custom field")
    func customIDs() {
        let withIDs = EvaluationContext(attributes: [
            "customIDs": .structure(["companyID": .string("acme"), "teamID": .int(7)])
        ])
        let withText = EvaluationContext(attributes: ["customIDs": .string("acme")])
        let expectedIDs: [String: String]? = ["companyID": "acme"]
        let expectedText: String? = "acme"

        let ids = StatsigUser(withIDs)
        let text = StatsigUser(withText)

        #expect(ids.customIDs == expectedIDs)
        #expect(ids.custom?["customIDs"] == nil)
        #expect(text.customIDs == nil)
        #expect(text.custom?["customIDs"] as? String == expectedText)
    }
}
#endif
