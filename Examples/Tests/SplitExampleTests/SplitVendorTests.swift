// Tests of the vendor's own mapping: each stubs MockSplitService and registers it in its own
// test container, so it can be copied into another file and still run. The SDK isn't set up here;
// SplitVendorSDKTests runs it.

#if canImport(Split)
import Afluent
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
import Mockable
import Split
@testable import SplitExample
import Synchronization
import Testing

@Suite("SplitVendor", .timeLimit(.minutes(1)))
struct SplitVendorTests {
    @Test("Starting hands the service the context it was given")
    func contextReachesService() async throws {
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key")
        let contexts = Mutex<[EvaluationContext]>([])
        let service = MockSplitService()
        given(service).updateContext(.any, configuration: .any, events: .any).willProduce { context, _, _ in
            contexts.withLock { $0.append(context) }
            return DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expected = [EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])]

        try await withTestContainer {
            Container.splitService.register { service }
            Container.splitClock.register { AnyClock(TestClock()) }
            let sut = SplitVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])).execute()
        }

        let actual = contexts.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A failed load fails the start work with the service's failure")
    func failedLoadThrows() async throws {
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key")
        let service = MockSplitService()
        given(service).updateContext(.any, configuration: .any, events: .any).willProduce { _, _, _ in
            DeferredTask { throw SplitVendor.Failure.serverError }.eraseToAnyUnitOfWork()
        }
        let expected = SplitVendor.Failure.serverError

        await withTestContainer {
            Container.splitService.register { service }
            Container.splitClock.register { AnyClock(TestClock()) }
            let sut = SplitVendor(configuration: configuration)

            await #expect(throws: expected) {
                try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
        }
    }

    @Test("Starting asks nothing of the SDK until the work runs")
    func startIsLazy() throws {
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key")
        let service = MockSplitService()

        withTestContainer {
            Container.splitService.register { service }
            Container.splitClock.register { AnyClock(TestClock()) }
            let sut = SplitVendor(configuration: configuration)

            _ = sut.start(for: EvaluationContext(targetingKey: "user-1"))
        }

        verify(service).updateContext(.any, configuration: .any, events: .any).called(.never)
    }

    @Test(
        "Resolving answers with the service's value whatever the context given, and throws the service's VendorError",
        arguments: [true, false]
    )
    func resolveIsServices(answers: Bool) throws {
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key")
        // Not the latest start's: the service evaluates for that one regardless.
        let context = EvaluationContext(targetingKey: "someone-else")
        let service = MockSplitService()
        if answers {
            given(service).resolve(.value("new_checkout")).willReturn(.string("on"))
        } else {
            given(service).resolve(.any).willThrow(VendorError.notReady)
        }
        let expected: Result<FlagValue?, VendorError> = answers ? .success(.string("on")) : .failure(.notReady)

        let actual = withTestContainer {
            Container.splitService.register { service }
            Container.splitClock.register { AnyClock(TestClock()) }
            let sut = SplitVendor(configuration: configuration)
            return Result { () throws(VendorError) in try sut.resolve("new_checkout", in: context) }
        }

        #expect(actual == expected)
    }

    @Test("Each time the latest load is the refresh interval old, the vendor refreshes")
    func runRefreshesOnInterval() async throws {
        let configuration = try SplitConfiguration(
            sdkKey: "client-side-sdk-key",
            refreshInterval: .seconds(30)
        )
        let clock = TestClock()
        let refreshed = SingleValueSubject<Void>()
        let refreshTimes = Mutex<[TestClock<Duration>.Instant]>([])
        let service = MockSplitService()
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
            Container.splitService.register { service }
            Container.splitClock.register { AnyClock(clock) }
            let sut = SplitVendor(configuration: configuration)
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
        let configuration = try SplitConfiguration(
            sdkKey: "client-side-sdk-key",
            refreshInterval: .seconds(30)
        )
        let clock = ImmediateClock()
        // The start ends only once the task running run() has begun.
        let running = SingleValueSubject<Void>()
        let refreshed = SingleValueSubject<Void>()
        let refreshTimes = Mutex<[ImmediateClock<Duration>.Instant]>([])
        let service = MockSplitService()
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
            Container.splitService.register { service }
            Container.splitClock.register { AnyClock(clock) }
            let sut = SplitVendor(configuration: configuration)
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
        let configuration = try SplitConfiguration(
            sdkKey: "client-side-sdk-key",
            refreshInterval: .seconds(30)
        )
        let clock = TestClock()
        let running = SingleValueSubject<Void>()
        let service = MockSplitService()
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
            Container.splitService.register { service }
            Container.splitClock.register { AnyClock(clock) }
            let sut = SplitVendor(configuration: configuration)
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
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key")
        let service = MockSplitService()
        given(service).status.willReturn(.stale(.rateLimited))
        let expected = SplitVendor.Status.stale(.rateLimited)

        let actual = withTestContainer {
            Container.splitService.register { service }
            Container.splitClock.register { AnyClock(TestClock()) }
            return SplitVendor(configuration: configuration).status
        }

        #expect(actual == expected)
    }

    @Test("A start and a refresh hand the service the configuration the vendor was made with")
    func configurationReachesService() async throws {
        let expected = try SplitConfiguration(sdkKey: "client-side-sdk-key", refreshInterval: .seconds(90))
        let clock = TestClock()
        let refreshed = SingleValueSubject<Void>()
        let service = MockSplitService()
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
            Container.splitService.register { service }
            Container.splitClock.register { AnyClock(clock) }
            let sut = SplitVendor(configuration: expected)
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

    @Test("A vendor made without a name is named SplitVendor")
    func defaultName() throws {
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key")
        let service = MockSplitService()
        let expected = "SplitVendor"

        let actual = withTestContainer {
            Container.splitService.register { service }
            Container.splitClock.register { AnyClock(TestClock()) }
            return SplitVendor(configuration: configuration).name
        }

        #expect(actual == expected)
    }
}

@Suite("SplitConfiguration")
struct SplitConfigurationTests {
    @Test("An SDK key that is empty or only whitespace throws emptySDKKey", arguments: ["", " ", "\n\t"])
    func emptySDKKey(sdkKey: String) {
        let expected = SplitConfiguration.InvalidArgument.emptySDKKey

        #expect(throws: expected) {
            try SplitConfiguration(sdkKey: sdkKey)
        }
    }

    @Test("A refresh interval of zero or less throws nonPositiveRefreshInterval", arguments: [Duration.zero, .seconds(-1)])
    func nonPositiveRefreshInterval(refreshInterval: Duration) {
        let expected = SplitConfiguration.InvalidArgument.nonPositiveRefreshInterval

        #expect(throws: expected) {
            try SplitConfiguration(sdkKey: "client-side-sdk-key", refreshInterval: refreshInterval)
        }
    }

    @Test("A ready timeout of zero or less throws nonPositiveReadyTimeout", arguments: [Duration.zero, .seconds(-1)])
    func nonPositiveReadyTimeout(readyTimeout: Duration) {
        let expected = SplitConfiguration.InvalidArgument.nonPositiveReadyTimeout

        #expect(throws: expected) {
            try SplitConfiguration(sdkKey: "client-side-sdk-key", readyTimeout: readyTimeout)
        }
    }

    @Test("The shortest positive refresh interval and ready timeout are accepted")
    func shortestDurations() throws {
        let expected = Duration.nanoseconds(1)

        let actual = try SplitConfiguration(sdkKey: "client-side-sdk-key", refreshInterval: expected, readyTimeout: expected)

        #expect(actual.refreshInterval == expected)
        #expect(actual.readyTimeout == expected)
    }

    @Test(
        "A cache prefix that is empty or holds anything but ASCII letters and digits throws invalidCachePrefix",
        arguments: ["", "my-app", "app/1", "café", "a b"]
    )
    func invalidCachePrefix(cachePrefix: String) {
        let expected = SplitConfiguration.InvalidArgument.invalidCachePrefix

        #expect(throws: expected) {
            try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        }
    }

    @Test("A cache prefix of ASCII letters and digits, or none, is accepted", arguments: [nil, "a", "MyApp2"] as [String?])
    func validCachePrefix(cachePrefix: String?) throws {
        let expected = cachePrefix

        let actual = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix).cachePrefix

        #expect(actual == expected)
    }

    @Test("An empty SDK key is reported before a non-positive refresh interval, ready timeout or invalid prefix")
    func sdkKeyCheckedFirst() {
        let expected = SplitConfiguration.InvalidArgument.emptySDKKey

        #expect(throws: expected) {
            try SplitConfiguration(sdkKey: "", refreshInterval: .zero, readyTimeout: .zero, cachePrefix: "")
        }
    }

    @Test("The SDK's configuration sends to the endpoints given, syncs once, streams nothing, and leaves the ready timeout to the vendor")
    func sdkConfiguration() throws {
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: "MyApp")
        let endpoints = ServiceEndpoints.builder().set(sdkEndpoint: "http://127.0.0.1:8080/route/sdk").build()
        let expectedReadyTimeout = -1
        let expectedPrefix = "MyApp"

        let actual = configuration.splitClientConfig(endpoints: endpoints)

        #expect(actual.serviceEndpoints === endpoints)
        #expect(!actual.syncEnabled)
        #expect(!actual.streamingEnabled)
        #expect(actual.sdkReadyTimeOut == expectedReadyTimeout)
        #expect(actual.prefix == expectedPrefix)
    }
}

@Suite("SplitSubject from an EvaluationContext")
struct SplitSubjectTests {
    @Test("The targeting key is the matching key, and a text bucketingKey attribute the bucketing key, which leaves the attributes")
    func keys() throws {
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: ["bucketingKey": .string("account-9"), "plan": .string("pro")]
        )
        let expectedMatchingKey = "user-1"
        let expectedBucketingKey: String? = "account-9"
        let expectedAttributes: [String: FlagValue] = ["plan": .string("pro")]

        let actual = try SplitSubject(validating: context)

        #expect(actual.matchingKey == expectedMatchingKey)
        #expect(actual.bucketingKey == expectedBucketingKey)
        #expect(actual.attributes == expectedAttributes)
        #expect(actual.key.matchingKey == expectedMatchingKey)
        #expect(actual.key.bucketingKey == expectedBucketingKey)
    }

    @Test("With no bucketingKey attribute there is no bucketing key, so Split buckets by the matching key")
    func noBucketingKey() throws {
        let context = EvaluationContext(targetingKey: "user-1")
        let expected: String? = nil

        let actual = try SplitSubject(validating: context).bucketingKey

        #expect(actual == expected)
    }

    @Test(
        "A missing, blank or overlong targeting key, or a bucketingKey that isn't such text, throws invalidContext",
        arguments: [
            EvaluationContext(),
            EvaluationContext(targetingKey: ""),
            EvaluationContext(targetingKey: " \n"),
            EvaluationContext(targetingKey: String(repeating: "k", count: 251)),
            EvaluationContext(targetingKey: "user-1", attributes: ["bucketingKey": .int(3)]),
            EvaluationContext(targetingKey: "user-1", attributes: ["bucketingKey": .string("")]),
            EvaluationContext(targetingKey: "user-1", attributes: ["bucketingKey": .string(String(repeating: "k", count: 251))])
        ]
    )
    func invalidContext(context: EvaluationContext) {
        let expected = SplitVendor.Failure.invalidContext

        #expect(throws: expected) {
            try SplitSubject(validating: context)
        }
    }

    @Test("A targeting key of exactly 250 characters is accepted")
    func longestKey() throws {
        let expected = String(repeating: "k", count: 250)

        let actual = try SplitSubject(validating: EvaluationContext(targetingKey: expected)).matchingKey

        #expect(actual == expected)
    }

    @Test("Text, whole numbers, decimals and Booleans are attributes as they are, a list of text a list, the rest JSON text, and nulls left out")
    func attributes() throws {
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: [
                "plan": .string("pro"),
                "age": .int(42),
                "score": .double(0.5),
                "beta": .bool(true),
                "tags": .list([.string("a"), .string("b")]),
                "mixed": .list([.string("a"), .int(1)]),
                "address": .structure(["city": .string("Lisbon"), "zip": .string("1000")]),
                "nothing": .null
            ]
        )
        let expectedKeys = ["address", "age", "beta", "mixed", "plan", "score", "tags"]
        let expectedPlan: String? = "pro"
        let expectedAge: Int? = 42
        let expectedScore: Double? = 0.5
        let expectedBeta: Bool? = true
        let expectedTags: [String]? = ["a", "b"]
        let expectedMixed: String? = #"["a",1]"#
        let expectedAddress: String? = #"{"city":"Lisbon","zip":"1000"}"#

        let actual = try SplitSubject(validating: context).splitAttributes

        #expect(actual.keys.sorted() == expectedKeys)
        #expect(actual["plan"] as? String == expectedPlan)
        #expect(actual["age"] as? Int == expectedAge)
        #expect(actual["score"] as? Double == expectedScore)
        #expect(actual["beta"] as? Bool == expectedBeta)
        #expect(actual["tags"] as? [String] == expectedTags)
        #expect(actual["mixed"] as? String == expectedMixed)
        #expect(actual["address"] as? String == expectedAddress)
    }
}
#endif
