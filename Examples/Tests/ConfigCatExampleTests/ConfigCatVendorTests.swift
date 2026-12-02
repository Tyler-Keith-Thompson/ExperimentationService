// Tests of the vendor's own mapping: each stubs MockConfigCatService and registers it in its own
// test container, so it can be copied into another file and still run. The SDK isn't set up here;
// ConfigCatVendorSDKTests runs it.

#if canImport(ConfigCat)
import Afluent
import Clocks
import ConfigCat
@testable import ConfigCatExample
import DependencyInjection
import FeatureFlags
import Foundation
import Mockable
import Synchronization
import Testing

@Suite("ConfigCatVendor", .timeLimit(.minutes(1)))
struct ConfigCatVendorTests {
    @Test("Starting hands the service the context it was given")
    func contextReachesService() async throws {
        let configuration = try ConfigCatConfiguration(sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB")
        let contexts = Mutex<[EvaluationContext]>([])
        let service = MockConfigCatService()
        given(service).updateContext(.any, configuration: .any, events: .any).willProduce { context, _, _ in
            contexts.withLock { $0.append(context) }
            return DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expected = [EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])]

        try await withTestContainer {
            Container.configCatService.register { service }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let sut = ConfigCatVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])).execute()
        }

        let actual = contexts.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A failed load fails the start work with the service's failure")
    func failedLoadThrows() async throws {
        let configuration = try ConfigCatConfiguration(sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB")
        let service = MockConfigCatService()
        given(service).updateContext(.any, configuration: .any, events: .any).willProduce { _, _, _ in
            DeferredTask { throw ConfigCatVendor.Failure.serverError }.eraseToAnyUnitOfWork()
        }
        let expected = ConfigCatVendor.Failure.serverError

        await withTestContainer {
            Container.configCatService.register { service }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let sut = ConfigCatVendor(configuration: configuration)

            await #expect(throws: expected) {
                try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
        }
    }

    @Test("Starting asks nothing of the SDK until the work runs")
    func startIsLazy() throws {
        let configuration = try ConfigCatConfiguration(sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB")
        let service = MockConfigCatService()

        withTestContainer {
            Container.configCatService.register { service }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let sut = ConfigCatVendor(configuration: configuration)

            _ = sut.start(for: EvaluationContext(targetingKey: "user-1"))
        }

        verify(service).updateContext(.any, configuration: .any, events: .any).called(.never)
    }

    @Test("Resolving answers with the service's value for the context given, and throws the service's VendorError", arguments: [true, false])
    func resolveIsServices(answers: Bool) throws {
        let configuration = try ConfigCatConfiguration(sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB")
        let context = EvaluationContext(targetingKey: "user-1")
        let service = MockConfigCatService()
        if answers {
            given(service).resolve(.value("new_checkout"), in: .value(context)).willReturn(.bool(true))
        } else {
            given(service).resolve(.any, in: .any).willThrow(VendorError.notReady)
        }
        let expected: Result<FlagValue?, VendorError> = answers ? .success(.bool(true)) : .failure(.notReady)

        let actual = withTestContainer {
            Container.configCatService.register { service }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let sut = ConfigCatVendor(configuration: configuration)
            return Result { () throws(VendorError) in try sut.resolve("new_checkout", in: context) }
        }

        #expect(actual == expected)
    }

    @Test("Each time the latest load is the refresh interval old, the vendor refreshes")
    func runRefreshesOnInterval() async throws {
        let configuration = try ConfigCatConfiguration(
            sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB",
            refreshInterval: .seconds(30)
        )
        let clock = TestClock()
        let refreshed = SingleValueSubject<Void>()
        let refreshTimes = Mutex<[TestClock<Duration>.Instant]>([])
        let service = MockConfigCatService()
        given(service)
            .updateContext(.any, configuration: .any, events: .any).willProduce { _, _, events in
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
            Container.configCatService.register { service }
            Container.configCatClock.register { AnyClock(clock) }
            let sut = ConfigCatVendor(configuration: configuration)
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

    @Test("Run started before the first start waits for it to end, then refreshes an interval later, on a clock that doesn't wait")
    func runWaitsForFirstLoad() async throws {
        let configuration = try ConfigCatConfiguration(
            sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB",
            refreshInterval: .seconds(30)
        )
        let clock = ImmediateClock()
        // The start ends only once the task running run() has begun.
        let running = SingleValueSubject<Void>()
        let refreshed = SingleValueSubject<Void>()
        let refreshTimes = Mutex<[ImmediateClock<Duration>.Instant]>([])
        let service = MockConfigCatService()
        given(service)
            .updateContext(.any, configuration: .any, events: .any).willProduce { _, _, events in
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
            Container.configCatService.register { service }
            Container.configCatClock.register { AnyClock(clock) }
            let sut = ConfigCatVendor(configuration: configuration)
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
        let configuration = try ConfigCatConfiguration(
            sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB",
            refreshInterval: .seconds(30)
        )
        let clock = TestClock()
        let running = SingleValueSubject<Void>()
        let service = MockConfigCatService()
        given(service)
            .updateContext(.any, configuration: .any, events: .any).willProduce { _, _, events in
                // Work cancelled before it runs throws CancellationError without loading, as the
                // service's does when its caller is cancelled first.
                let load = DeferredTask {
                    events.began()
                    events.ended()
                }
                load.cancel()
                return load.eraseToAnyUnitOfWork()
            }
            .refresh(configuration: .any).willProduce { _ in DeferredTask {}.eraseToAnyUnitOfWork() }

        try await withTestContainer {
            Container.configCatService.register { service }
            Container.configCatClock.register { AnyClock(clock) }
            let sut = ConfigCatVendor(configuration: configuration)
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
        let configuration = try ConfigCatConfiguration(sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB")
        let service = MockConfigCatService()
        given(service).status.willReturn(.stale(.rateLimited))
        let expected = ConfigCatVendor.Status.stale(.rateLimited)

        let actual = withTestContainer {
            Container.configCatService.register { service }
            Container.configCatClock.register { AnyClock(TestClock()) }
            return ConfigCatVendor(configuration: configuration).status
        }

        #expect(actual == expected)
    }

    @Test("A start and a refresh hand the service the configuration the vendor was made with")
    func configurationReachesService() async throws {
        let expected = try ConfigCatConfiguration(
            sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB",
            refreshInterval: .seconds(90)
        )
        let clock = TestClock()
        let refreshed = SingleValueSubject<Void>()
        let service = MockConfigCatService()
        given(service)
            .updateContext(.any, configuration: .any, events: .any).willProduce { _, _, events in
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
            Container.configCatService.register { service }
            Container.configCatClock.register { AnyClock(clock) }
            let sut = ConfigCatVendor(configuration: expected)
            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            let refreshing = Task { await sut.run() }

            await clock.advance(by: .seconds(91))
            try await refreshed.execute()
            refreshing.cancel()
            await refreshing.value
        }

        verify(service).updateContext(.any, configuration: .value(expected), events: .any).called(.once)
        verify(service).refresh(configuration: .value(expected)).called(.once)
    }

    @Test("A vendor made without a name is named ConfigCatVendor")
    func defaultName() throws {
        let configuration = try ConfigCatConfiguration(sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB")
        let service = MockConfigCatService()
        let expected = "ConfigCatVendor"

        let actual = withTestContainer {
            Container.configCatService.register { service }
            Container.configCatClock.register { AnyClock(TestClock()) }
            return ConfigCatVendor(configuration: configuration).name
        }

        #expect(actual == expected)
    }
}

@Suite("ConfigCatConfiguration")
struct ConfigCatConfigurationTests {
    @Test(
        "An SDK key of neither of ConfigCat's shapes throws malformedSDKKey",
        arguments: [
            "",
            "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA",
            "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB",
            "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBBB",
            "configcat-sdk-2/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB",
            "configcat-proxy/my-proxy",
            "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB/",
            "AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBB"
        ]
    )
    func malformedSDKKey(sdkKey: String) {
        let expected = ConfigCatConfiguration.InvalidArgument.malformedSDKKey

        #expect(throws: expected) {
            try ConfigCatConfiguration(sdkKey: sdkKey)
        }
    }

    @Test(
        "An SDK key of either of ConfigCat's shapes is accepted",
        arguments: [
            "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB",
            "AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB"
        ]
    )
    func wellFormedSDKKey(sdkKey: String) throws {
        let expected = sdkKey

        let actual = try ConfigCatConfiguration(sdkKey: sdkKey).sdkKey

        #expect(actual == expected)
    }

    @Test("A refresh interval of zero or less throws nonPositiveRefreshInterval", arguments: [Duration.zero, .seconds(-1)])
    func nonPositiveRefreshInterval(refreshInterval: Duration) {
        let expected = ConfigCatConfiguration.InvalidArgument.nonPositiveRefreshInterval

        #expect(throws: expected) {
            try ConfigCatConfiguration(
                sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB",
                refreshInterval: refreshInterval
            )
        }
    }

    @Test("The shortest positive refresh interval is accepted")
    func shortestRefreshInterval() throws {
        let expected = Duration.nanoseconds(1)

        let actual = try ConfigCatConfiguration(
            sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB",
            refreshInterval: expected
        ).refreshInterval

        #expect(actual == expected)
    }

    @Test("A malformed SDK key is reported before a non-positive refresh interval")
    func sdkKeyCheckedFirst() {
        let expected = ConfigCatConfiguration.InvalidArgument.malformedSDKKey

        #expect(throws: expected) {
            try ConfigCatConfiguration(sdkKey: "", refreshInterval: .zero)
        }
    }

    @Test("The SDK's options poll manually, cache nothing, and send through the session configuration given")
    func sdkOptions() throws {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        let configuration = try ConfigCatConfiguration(sdkKey: "configcat-sdk-1/AAAAAAAAAAAAAAAAAAAAAA/BBBBBBBBBBBBBBBBBBBBBB")
        let expectedPollingMode = PollingModes.manualPoll().identifier

        let actual = configuration.configCatOptions(sessionConfiguration: sessionConfiguration)

        #expect(actual.pollingMode.identifier == expectedPollingMode)
        #expect(actual.configCache == nil)
        #expect(actual.sessionConfiguration === sessionConfiguration)
    }
}

@Suite("ConfigCatUser from an EvaluationContext")
struct ConfigCatUserTests {
    @Test("The targeting key is the identifier, and the text attributes email and country fill their fields")
    func wellKnownFields() throws {
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: ["email": .string("ada@example.com"), "country": .string("NZ")]
        )
        let expectedIdentifier = "user-1"
        let expectedEmail = "ada@example.com"
        let expectedCountry = "NZ"

        let actual = try #require(ConfigCatUser(context))

        #expect(actual.identifier == expectedIdentifier)
        #expect(actual.attribute(for: ConfigCatUser.emailKey) as? String == expectedEmail)
        #expect(actual.attribute(for: ConfigCatUser.countryKey) as? String == expectedCountry)
        #expect(actual.attribute(for: "email") == nil)
        #expect(actual.attribute(for: "country") == nil)
    }

    @Test("An empty context is no user, which ConfigCat evaluates without targeting")
    func emptyContextIsNoUser() {
        let actual = ConfigCatUser(EvaluationContext())

        #expect(actual == nil)
    }

    @Test("A context with attributes and no targeting key has the empty identifier")
    func attributesWithoutTargetingKey() throws {
        let expected = ""

        let actual = try #require(ConfigCatUser(EvaluationContext(attributes: ["plan": .string("pro")])))

        #expect(actual.identifier == expected)
    }

    @Test("Other attributes are custom: text and numbers as they are, Booleans as text, lists of text as lists, the rest as JSON text, no nulls")
    func customAttributes() throws {
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: [
                "plan": .string("pro"),
                "seats": .int(3),
                "score": .double(4.5),
                "beta": .bool(true),
                "roles": .list([.string("admin"), .string("ops")]),
                "mixed": .list([.string("a"), .int(1)]),
                "address": .structure(["city": .string("Wellington"), "zip": .string("6011")]),
                "nickname": .null
            ]
        )
        let expectedPlan = "pro"
        let expectedSeats = 3
        let expectedScore = 4.5
        let expectedBeta = "true"
        let expectedRoles = ["admin", "ops"]
        let expectedMixed = #"["a",1]"#
        let expectedAddress = #"{"city":"Wellington","zip":"6011"}"#

        let actual = try #require(ConfigCatUser(context))

        #expect(actual.attribute(for: "plan") as? String == expectedPlan)
        #expect(actual.attribute(for: "seats") as? Int == expectedSeats)
        #expect(actual.attribute(for: "score") as? Double == expectedScore)
        #expect(actual.attribute(for: "beta") as? String == expectedBeta)
        #expect(actual.attribute(for: "roles") as? [String] == expectedRoles)
        #expect(actual.attribute(for: "mixed") as? String == expectedMixed)
        #expect(actual.attribute(for: "address") as? String == expectedAddress)
        #expect(actual.attribute(for: "nickname") == nil)
    }

    @Test("A well-known attribute that isn't text is a custom attribute instead")
    func nonTextWellKnownAttribute() throws {
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["email": .int(7)])
        let expected = 7

        let actual = try #require(ConfigCatUser(context))

        #expect(actual.attribute(for: ConfigCatUser.emailKey) == nil)
        #expect(actual.attribute(for: "email") as? Int == expected)
    }
}
#endif
