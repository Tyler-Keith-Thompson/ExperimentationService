// Tests of the SDK path: each opts into the real service with
// `Container.launchDarklyService.useProduction()` and starts the SDK's real client through
// MockLaunchDarklyClientStarter, which hands the SDK's internal start RecordedServices
// (RecordedServices.swift). LaunchDarkly's servers are MockLaunchDarklyNetwork: its streams deliver
// Fixtures/evaluation-response.json, the flags a stream's "put" event or a poll gives, as recorded
// from LaunchDarkly's client-side endpoints, and Fixtures/patch-event.json is a recorded "patch".
//
// Each test is self-contained: it builds its own mocks, so it can be copied into another file and
// still run. The suite is serialized because the SDK keeps one client per process, and each test
// ends once its vendor's changes have ended: the vendor's service closes the client it started
// before it ends them, so a late release can't close the next test's client.
//
// Only the reconnection test waits on real time, for the SDK's backoff; see it for why.

#if canImport(LaunchDarkly)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation
@testable import LaunchDarkly
@testable import LaunchDarklyExample
import LDSwiftEventSource
import Mockable
import Synchronization
import Testing

@Suite("LaunchDarklyVendor through the SDK", .serialized, .timeLimit(.minutes(1)))
struct LaunchDarklyVendorSDKTests {
    private struct Banner: Codable, Equatable, FlagValueConvertible {
        let title: String
        let discount: Double
        let colors: [String]
    }

    @Test("Bool, String, number and JSON flags resolve from a recorded evaluation response through the SDK")
    func fixtureThroughSDK() async throws {
        let url = try #require(Bundle.module.url(forResource: "evaluation-response", withExtension: "json", subdirectory: "Fixtures"))
        let evaluations = try String(contentsOf: url, encoding: .utf8)
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let latest = Mutex<StreamConnection?>(nil)
        let stream = MockLaunchDarklyStream(policy: .relaxedVoid)
        given(stream).start().willProduce {
            // Off the caller's queue, as the SDK's own stream delivers events.
            guard let connection = latest.withLock({ $0 }) else { return }
            DispatchQueue.global().async {
                connection.handler.onMessage(eventType: "put", messageEvent: MessageEvent(data: evaluations))
            }
        }
        let network = MockLaunchDarklyNetwork(policy: [.relaxedVoid, .relaxedOptional])
        given(network).config.willReturn(configuration.ldConfig)
        given(network).createEventSource(useReport: .any, handler: .any, errorHandler: .any).willProduce { _, handler, errorHandler in
            latest.withLock { $0 = StreamConnection(handler: handler, errorHandler: errorHandler) }
            return stream
        }
        let cache = MockLaunchDarklyKeyedValueCache(policy: [.relaxedVoid, .relaxedOptional])
        given(cache).keys().willReturn([])
        let reachability = MockLaunchDarklyNetworkReporter()
        given(reachability).isConnectedToNetwork().willReturn(true)
        let services = RecordedServices(
            network: network,
            cache: cache,
            reachability: reachability,
            cacheConverter: MockLaunchDarklyCacheConverter(policy: .relaxedVoid)
        )
        let starter = MockLaunchDarklyClientStarter()
        given(starter).start(config: .any, context: .any, startWaitSeconds: .any, completion: .any).willProduce { config, context, wait, completion in
            // On the main queue, as the public start calls back.
            LDClient.start(serviceFactory: services, config: config, context: context, startWaitSeconds: wait) { timedOut in
                DispatchQueue.main.async { completion(timedOut) }
            }
        }
        let expectedCheckout = FlagEvaluation(value: true, reason: .resolved(by: "launchdarkly"))
        let expectedLayout = FlagEvaluation(value: "stepped", reason: .resolved(by: "launchdarkly"))
        let expectedLimit = FlagEvaluation(value: 25, reason: .resolved(by: "launchdarkly"))
        let expectedBanner = FlagEvaluation(
            value: Banner(title: "Spring sale", discount: 0.2, colors: ["red", "gold"]),
            reason: .resolved(by: "launchdarkly")
        )

        let actual = try await withTestContainer {
            Container.launchDarklyService.useProduction()
            Container.launchDarklyClientStarter.register { starter }
            let vendor = LaunchDarklyVendor(configuration: configuration, name: "launchdarkly")
            let sut = FlagClient(vendor: vendor)

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (
                checkout: sut.evaluation(of: FeatureFlag("new-checkout", default: false)),
                layout: sut.evaluation(of: FeatureFlag("checkout-layout", default: "control")),
                limit: sut.evaluation(of: FeatureFlag("max-items", default: 10)),
                banner: sut.evaluation(of: FeatureFlag("banner", default: Banner(title: "", discount: 0, colors: []))),
                changes: vendor.changes
            )
        }
        // The vendor is gone: its changes end once its service has closed the SDK's client.
        for try await _ in actual.changes {}

        #expect(actual.checkout == expectedCheckout)
        #expect(actual.layout == expectedLayout)
        #expect(actual.limit == expectedLimit)
        #expect(actual.banner == expectedBanner)
    }

    @Test("A recorded stream patch event emits the patched flag's key on changes, and the flag resolves to its new value")
    func patchEmitsChange() async throws {
        let patchURL = try #require(Bundle.module.url(forResource: "patch-event", withExtension: "json", subdirectory: "Fixtures"))
        let patch = try String(contentsOf: patchURL, encoding: .utf8)
        let url = try #require(Bundle.module.url(forResource: "evaluation-response", withExtension: "json", subdirectory: "Fixtures"))
        let evaluations = try String(contentsOf: url, encoding: .utf8)
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let latest = Mutex<StreamConnection?>(nil)
        let stream = MockLaunchDarklyStream(policy: .relaxedVoid)
        given(stream).start().willProduce {
            guard let connection = latest.withLock({ $0 }) else { return }
            DispatchQueue.global().async {
                connection.handler.onMessage(eventType: "put", messageEvent: MessageEvent(data: evaluations))
            }
        }
        let network = MockLaunchDarklyNetwork(policy: [.relaxedVoid, .relaxedOptional])
        given(network).config.willReturn(configuration.ldConfig)
        given(network).createEventSource(useReport: .any, handler: .any, errorHandler: .any).willProduce { _, handler, errorHandler in
            latest.withLock { $0 = StreamConnection(handler: handler, errorHandler: errorHandler) }
            return stream
        }
        let cache = MockLaunchDarklyKeyedValueCache(policy: [.relaxedVoid, .relaxedOptional])
        given(cache).keys().willReturn([])
        let reachability = MockLaunchDarklyNetworkReporter()
        given(reachability).isConnectedToNetwork().willReturn(true)
        let services = RecordedServices(
            network: network,
            cache: cache,
            reachability: reachability,
            cacheConverter: MockLaunchDarklyCacheConverter(policy: .relaxedVoid)
        )
        let starter = MockLaunchDarklyClientStarter()
        given(starter).start(config: .any, context: .any, startWaitSeconds: .any, completion: .any).willProduce { config, context, wait, completion in
            // On the main queue, as the public start calls back.
            LDClient.start(serviceFactory: services, config: config, context: context, startWaitSeconds: wait) { timedOut in
                DispatchQueue.main.async { completion(timedOut) }
            }
        }
        let expectedKey: String? = "new-checkout"
        let expected = FlagEvaluation(value: false, reason: .resolved(by: "LaunchDarklyVendor"))

        let actual = try await withTestContainer {
            Container.launchDarklyService.useProduction()
            Container.launchDarklyClientStarter.register { starter }
            let vendor = LaunchDarklyVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            var changes = vendor.changes.makeAsyncIterator()
            let connection = try #require(latest.withLock { $0 })

            connection.handler.onMessage(eventType: "patch", messageEvent: MessageEvent(data: patch))
            return (
                key: try await changes.next(),
                evaluation: sut.evaluation(of: FeatureFlag("new-checkout", default: true)),
                changes: vendor.changes
            )
        }
        // The vendor is gone: its changes end once its service has closed the SDK's client.
        for try await _ in actual.changes {}

        #expect(actual.key == expectedKey)
        #expect(actual.evaluation == expected)
    }

    // The SDK backs off before reconnecting: a second, less up to half of it at random, on a
    // Foundation Timer on the main run loop. It takes no clock, so a TestClock can't advance it;
    // this test waits that second out, gated on the reconnection itself rather than on a sleep.
    @Test("A dropped stream reconnects after the SDK's backoff, and a patch on the new stream emits on changes")
    func droppedStreamReconnects() async throws {
        let patchURL = try #require(Bundle.module.url(forResource: "patch-event", withExtension: "json", subdirectory: "Fixtures"))
        let patch = try String(contentsOf: patchURL, encoding: .utf8)
        let url = try #require(Bundle.module.url(forResource: "evaluation-response", withExtension: "json", subdirectory: "Fixtures"))
        let evaluations = try String(contentsOf: url, encoding: .utf8)
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let latest = Mutex<StreamConnection?>(nil)
        let connections = PassthroughSubject<StreamConnection>()
        let stream = MockLaunchDarklyStream(policy: .relaxedVoid)
        given(stream).start().willProduce {
            guard let connection = latest.withLock({ $0 }) else { return }
            DispatchQueue.global().async {
                connection.handler.onMessage(eventType: "put", messageEvent: MessageEvent(data: evaluations))
            }
        }
        let network = MockLaunchDarklyNetwork(policy: [.relaxedVoid, .relaxedOptional])
        given(network).config.willReturn(configuration.ldConfig)
        given(network).createEventSource(useReport: .any, handler: .any, errorHandler: .any).willProduce { _, handler, errorHandler in
            let connection = StreamConnection(handler: handler, errorHandler: errorHandler)
            latest.withLock { $0 = connection }
            connections.send(connection)
            return stream
        }
        let cache = MockLaunchDarklyKeyedValueCache(policy: [.relaxedVoid, .relaxedOptional])
        given(cache).keys().willReturn([])
        let reachability = MockLaunchDarklyNetworkReporter()
        given(reachability).isConnectedToNetwork().willReturn(true)
        let services = RecordedServices(
            network: network,
            cache: cache,
            reachability: reachability,
            cacheConverter: MockLaunchDarklyCacheConverter(policy: .relaxedVoid)
        )
        let starter = MockLaunchDarklyClientStarter()
        given(starter).start(config: .any, context: .any, startWaitSeconds: .any, completion: .any).willProduce { config, context, wait, completion in
            // On the main queue, as the public start calls back.
            LDClient.start(serviceFactory: services, config: config, context: context, startWaitSeconds: wait) { timedOut in
                DispatchQueue.main.async { completion(timedOut) }
            }
        }
        let expectedAction = ConnectionErrorAction.shutdown
        let expectedKey: String? = "new-checkout"

        let actual = try await withTestContainer {
            Container.launchDarklyService.useProduction()
            Container.launchDarklyClientStarter.register { starter }
            let sut = LaunchDarklyVendor(configuration: configuration)
            // Released early, the vendor would close the SDK's client before it reconnects.
            // withExtendedLifetime has no async body here, so it runs empty once the reads are done.
            defer { withExtendedLifetime(sut) {} }
            var opened = connections.makeAsyncIterator()
            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            let first = try #require(try await opened.next())
            var changes = sut.changes.makeAsyncIterator()

            let action = first.errorHandler?(URLError(.networkConnectionLost))
            let reconnected = try #require(try await opened.next())
            reconnected.handler.onMessage(eventType: "patch", messageEvent: MessageEvent(data: patch))
            return (action: action, key: try await changes.next(), changes: sut.changes)
        }
        // The vendor is gone: its changes end once its service has closed the SDK's client.
        for try await _ in actual.changes {}

        #expect(actual.action == expectedAction)
        #expect(actual.key == expectedKey)
        verify(stream).stop().called(.atLeastOnce)
    }

    @Test("A flag absent from the response, or null in it, resolves to nil, so a client asks its next vendor, then the default")
    func absentAndNullFallThrough() async throws {
        let url = try #require(Bundle.module.url(forResource: "evaluation-response", withExtension: "json", subdirectory: "Fixtures"))
        let evaluations = try String(contentsOf: url, encoding: .utf8)
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let latest = Mutex<StreamConnection?>(nil)
        let stream = MockLaunchDarklyStream(policy: .relaxedVoid)
        given(stream).start().willProduce {
            guard let connection = latest.withLock({ $0 }) else { return }
            DispatchQueue.global().async {
                connection.handler.onMessage(eventType: "put", messageEvent: MessageEvent(data: evaluations))
            }
        }
        let network = MockLaunchDarklyNetwork(policy: [.relaxedVoid, .relaxedOptional])
        given(network).config.willReturn(configuration.ldConfig)
        given(network).createEventSource(useReport: .any, handler: .any, errorHandler: .any).willProduce { _, handler, errorHandler in
            latest.withLock { $0 = StreamConnection(handler: handler, errorHandler: errorHandler) }
            return stream
        }
        let cache = MockLaunchDarklyKeyedValueCache(policy: [.relaxedVoid, .relaxedOptional])
        given(cache).keys().willReturn([])
        let reachability = MockLaunchDarklyNetworkReporter()
        given(reachability).isConnectedToNetwork().willReturn(true)
        let services = RecordedServices(
            network: network,
            cache: cache,
            reachability: reachability,
            cacheConverter: MockLaunchDarklyCacheConverter(policy: .relaxedVoid)
        )
        let starter = MockLaunchDarklyClientStarter()
        given(starter).start(config: .any, context: .any, startWaitSeconds: .any, completion: .any).willProduce { config, context, wait, completion in
            // On the main queue, as the public start calls back.
            LDClient.start(serviceFactory: services, config: config, context: context, startWaitSeconds: wait) { timedOut in
                DispatchQueue.main.async { completion(timedOut) }
            }
        }
        let expectedAbsent: FlagValue? = nil
        let expectedNull: FlagValue? = nil
        let expectedNext = FlagEvaluation(value: "bundled", reason: .resolved(by: "bundled"))
        let expectedDefault = FlagEvaluation(value: false, reason: .default)

        let actual = try await withTestContainer {
            Container.launchDarklyService.useProduction()
            Container.launchDarklyClientStarter.register { starter }
            let vendor = LaunchDarklyVendor(configuration: configuration)
            let sut = FlagClient(vendors: [vendor, StaticVendor(["retired-banner": .string("bundled")], name: "bundled")])

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (
                absent: vendor.resolve("unknown", in: EvaluationContext()),
                null: vendor.resolve("retired-banner", in: EvaluationContext()),
                next: sut.evaluation(of: FeatureFlag("retired-banner", default: "default")),
                fallback: sut.evaluation(of: FeatureFlag("unknown", default: false)),
                changes: vendor.changes
            )
        }
        // The vendor is gone: its changes end once its service has closed the SDK's client.
        for try await _ in actual.changes {}

        #expect(actual.absent == expectedAbsent)
        #expect(actual.null == expectedNull)
        #expect(actual.next == expectedNext)
        #expect(actual.fallback == expectedDefault)
    }

    @Test("Starting again for another context switches the started client to it, over a new stream")
    func secondStartIdentifies() async throws {
        let url = try #require(Bundle.module.url(forResource: "evaluation-response", withExtension: "json", subdirectory: "Fixtures"))
        let evaluations = try String(contentsOf: url, encoding: .utf8)
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let latest = Mutex<StreamConnection?>(nil)
        let stream = MockLaunchDarklyStream(policy: .relaxedVoid)
        given(stream).start().willProduce {
            guard let connection = latest.withLock({ $0 }) else { return }
            DispatchQueue.global().async {
                connection.handler.onMessage(eventType: "put", messageEvent: MessageEvent(data: evaluations))
            }
        }
        let network = MockLaunchDarklyNetwork(policy: [.relaxedVoid, .relaxedOptional])
        given(network).config.willReturn(configuration.ldConfig)
        given(network).createEventSource(useReport: .any, handler: .any, errorHandler: .any).willProduce { _, handler, errorHandler in
            latest.withLock { $0 = StreamConnection(handler: handler, errorHandler: errorHandler) }
            return stream
        }
        let cache = MockLaunchDarklyKeyedValueCache(policy: [.relaxedVoid, .relaxedOptional])
        given(cache).keys().willReturn([])
        let reachability = MockLaunchDarklyNetworkReporter()
        given(reachability).isConnectedToNetwork().willReturn(true)
        let services = RecordedServices(
            network: network,
            cache: cache,
            reachability: reachability,
            cacheConverter: MockLaunchDarklyCacheConverter(policy: .relaxedVoid)
        )
        let starter = MockLaunchDarklyClientStarter()
        given(starter).start(config: .any, context: .any, startWaitSeconds: .any, completion: .any).willProduce { config, context, wait, completion in
            // On the main queue, as the public start calls back.
            LDClient.start(serviceFactory: services, config: config, context: context, startWaitSeconds: wait) { timedOut in
                DispatchQueue.main.async { completion(timedOut) }
            }
        }
        let expected = FlagEvaluation(value: "stepped", reason: .resolved(by: "LaunchDarklyVendor"))
        let expectedKey: String? = "user-2"

        let actual = try await withTestContainer {
            Container.launchDarklyService.useProduction()
            Container.launchDarklyClientStarter.register { starter }
            let vendor = LaunchDarklyVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()

            try await vendor.start(for: EvaluationContext(targetingKey: "user-2")).execute()
            return (
                evaluation: sut.evaluation(of: FeatureFlag("checkout-layout", default: "control")),
                key: LDClient.get()?.context.contextKeys()["user"],
                changes: vendor.changes
            )
        }
        // The vendor is gone: its changes end once its service has closed the SDK's client.
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.key == expectedKey)
        verify(starter).start(config: .any, context: .any, startWaitSeconds: .any, completion: .any).called(.once)
        verify(network).createEventSource(useReport: .any, handler: .any, errorHandler: .any).called(2)
    }

    @Test("A start whose flags don't arrive within the start wait time throws timedOut, and flags keep their defaults")
    func startTimesOut() async throws {
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key", startWaitTime: .milliseconds(1))
        // A stream that opens and never delivers.
        let stream = MockLaunchDarklyStream(policy: .relaxedVoid)
        let network = MockLaunchDarklyNetwork(policy: [.relaxedVoid, .relaxedOptional])
        given(network).config.willReturn(configuration.ldConfig)
        given(network).createEventSource(useReport: .any, handler: .any, errorHandler: .any).willReturn(stream)
        let cache = MockLaunchDarklyKeyedValueCache(policy: [.relaxedVoid, .relaxedOptional])
        given(cache).keys().willReturn([])
        let reachability = MockLaunchDarklyNetworkReporter()
        given(reachability).isConnectedToNetwork().willReturn(true)
        let services = RecordedServices(
            network: network,
            cache: cache,
            reachability: reachability,
            cacheConverter: MockLaunchDarklyCacheConverter(policy: .relaxedVoid)
        )
        let starter = MockLaunchDarklyClientStarter()
        given(starter).start(config: .any, context: .any, startWaitSeconds: .any, completion: .any).willProduce { config, context, wait, completion in
            // On the main queue, as the public start calls back.
            LDClient.start(serviceFactory: services, config: config, context: context, startWaitSeconds: wait) { timedOut in
                DispatchQueue.main.async { completion(timedOut) }
            }
        }
        let expectedError = LaunchDarklyStartError.timedOut
        let expected = FlagEvaluation(value: false, reason: .default)

        let actual = await withTestContainer {
            Container.launchDarklyService.useProduction()
            Container.launchDarklyClientStarter.register { starter }
            let vendor = LaunchDarklyVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            await #expect(throws: expectedError) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (evaluation: sut.evaluation(of: FeatureFlag("new-checkout", default: false)), changes: vendor.changes)
        }
        // The vendor is gone: its changes end once its service has closed the SDK's client.
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
    }

    @Test("A released vendor's changes ends, and the SDK's client is closed")
    func releasedVendorEndsChanges() async throws {
        let url = try #require(Bundle.module.url(forResource: "evaluation-response", withExtension: "json", subdirectory: "Fixtures"))
        let evaluations = try String(contentsOf: url, encoding: .utf8)
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let latest = Mutex<StreamConnection?>(nil)
        let stream = MockLaunchDarklyStream(policy: .relaxedVoid)
        given(stream).start().willProduce {
            guard let connection = latest.withLock({ $0 }) else { return }
            DispatchQueue.global().async {
                connection.handler.onMessage(eventType: "put", messageEvent: MessageEvent(data: evaluations))
            }
        }
        let network = MockLaunchDarklyNetwork(policy: [.relaxedVoid, .relaxedOptional])
        given(network).config.willReturn(configuration.ldConfig)
        given(network).createEventSource(useReport: .any, handler: .any, errorHandler: .any).willProduce { _, handler, errorHandler in
            latest.withLock { $0 = StreamConnection(handler: handler, errorHandler: errorHandler) }
            return stream
        }
        let cache = MockLaunchDarklyKeyedValueCache(policy: [.relaxedVoid, .relaxedOptional])
        given(cache).keys().willReturn([])
        let reachability = MockLaunchDarklyNetworkReporter()
        given(reachability).isConnectedToNetwork().willReturn(true)
        let services = RecordedServices(
            network: network,
            cache: cache,
            reachability: reachability,
            cacheConverter: MockLaunchDarklyCacheConverter(policy: .relaxedVoid)
        )
        let starter = MockLaunchDarklyClientStarter()
        given(starter).start(config: .any, context: .any, startWaitSeconds: .any, completion: .any).willProduce { config, context, wait, completion in
            // On the main queue, as the public start calls back.
            LDClient.start(serviceFactory: services, config: config, context: context, startWaitSeconds: wait) { timedOut in
                DispatchQueue.main.async { completion(timedOut) }
            }
        }
        let expected: String? = nil

        let actual = try await withTestContainer {
            Container.launchDarklyService.useProduction()
            Container.launchDarklyClientStarter.register { starter }
            var vendor: LaunchDarklyVendor? = LaunchDarklyVendor(configuration: configuration)
            try await vendor?.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            var changes = try #require(vendor?.changes.makeAsyncIterator())

            vendor = nil
            return (change: try await changes.next(), closed: LDClient.get() == nil)
        }

        #expect(actual.change == expected)
        #expect(actual.closed)
    }

    @Test("A second vendor's start switches the process's client to its context, and only releasing the vendor that started it closes it")
    func secondVendorSharesClient() async throws {
        let url = try #require(Bundle.module.url(forResource: "evaluation-response", withExtension: "json", subdirectory: "Fixtures"))
        let evaluations = try String(contentsOf: url, encoding: .utf8)
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let latest = Mutex<StreamConnection?>(nil)
        let stream = MockLaunchDarklyStream(policy: .relaxedVoid)
        given(stream).start().willProduce {
            guard let connection = latest.withLock({ $0 }) else { return }
            DispatchQueue.global().async {
                connection.handler.onMessage(eventType: "put", messageEvent: MessageEvent(data: evaluations))
            }
        }
        let network = MockLaunchDarklyNetwork(policy: [.relaxedVoid, .relaxedOptional])
        given(network).config.willReturn(configuration.ldConfig)
        given(network).createEventSource(useReport: .any, handler: .any, errorHandler: .any).willProduce { _, handler, errorHandler in
            latest.withLock { $0 = StreamConnection(handler: handler, errorHandler: errorHandler) }
            return stream
        }
        let cache = MockLaunchDarklyKeyedValueCache(policy: [.relaxedVoid, .relaxedOptional])
        given(cache).keys().willReturn([])
        let reachability = MockLaunchDarklyNetworkReporter()
        given(reachability).isConnectedToNetwork().willReturn(true)
        let services = RecordedServices(
            network: network,
            cache: cache,
            reachability: reachability,
            cacheConverter: MockLaunchDarklyCacheConverter(policy: .relaxedVoid)
        )
        let starter = MockLaunchDarklyClientStarter()
        given(starter).start(config: .any, context: .any, startWaitSeconds: .any, completion: .any).willProduce { config, context, wait, completion in
            // On the main queue, as the public start calls back.
            LDClient.start(serviceFactory: services, config: config, context: context, startWaitSeconds: wait) { timedOut in
                DispatchQueue.main.async { completion(timedOut) }
            }
        }
        let expectedKey: String? = "user-2"
        let expectedValue: FlagValue? = .string("stepped")

        let actual = try await withTestContainer {
            Container.launchDarklyService.useProduction()
            Container.launchDarklyClientStarter.register { starter }
            var first: LaunchDarklyVendor? = LaunchDarklyVendor(configuration: configuration)
            var second: LaunchDarklyVendor? = LaunchDarklyVendor(configuration: configuration)
            var firstChanges = try #require(first?.changes.makeAsyncIterator())
            var secondChanges = try #require(second?.changes.makeAsyncIterator())
            try await first?.start(for: EvaluationContext(targetingKey: "user-1")).execute()

            try await second?.start(for: EvaluationContext(targetingKey: "user-2")).execute()
            let key = LDClient.get()?.context.contextKeys()["user"]
            let firstValue = first?.resolve("checkout-layout", in: EvaluationContext())
            let secondValue = second?.resolve("checkout-layout", in: EvaluationContext())
            second = nil
            while try await secondChanges.next() != nil {}
            let openAfterSecond = LDClient.get() != nil
            first = nil
            while try await firstChanges.next() != nil {}
            return (
                key: key,
                firstValue: firstValue,
                secondValue: secondValue,
                openAfterSecond: openAfterSecond,
                closedAfterFirst: LDClient.get() == nil
            )
        }

        #expect(actual.key == expectedKey)
        #expect(actual.firstValue == expectedValue)
        #expect(actual.secondValue == expectedValue)
        #expect(actual.openAfterSecond)
        #expect(actual.closedAfterFirst)
        verify(starter).start(config: .any, context: .any, startWaitSeconds: .any, completion: .any).called(.once)
        verify(network).createEventSource(useReport: .any, handler: .any, errorHandler: .any).called(2)
    }
}
#endif
