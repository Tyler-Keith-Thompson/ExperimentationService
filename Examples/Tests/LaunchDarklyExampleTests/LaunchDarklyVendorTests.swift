// Tests of the vendor's own mapping: each stubs MockLaunchDarklyService and registers it in its own
// test container, so it can be copied into another file and still run. The SDK's client isn't
// started here; LaunchDarklyVendorSDKTests runs it.

#if canImport(LaunchDarkly)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation
@testable import LaunchDarkly
@testable import LaunchDarklyExample
import Mockable
import Synchronization
import Testing

@Suite("LaunchDarklyVendor", .timeLimit(.minutes(1)))
struct LaunchDarklyVendorTests {
    @Test("A context is encoded for flag requests as LaunchDarkly expects: kind user, the targeting key as key, attributes as custom ones")
    func contextEncodedForFlagRequests() async throws {
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: [
                "name": .string("Ada"),
                "plan": .string("pro"),
                "seats": .int(3),
                "beta": .bool(true),
                "ratio": .double(0.25),
                "tags": .list([.string("a"), .string("b")]),
                "address": .structure(["city": .string("Oslo")]),
                "email": .string("ada@example.com"),
                "privateAttributes": .list([.string("email")]),
                "nickname": .null
            ]
        )
        let identified = Mutex<LDContext?>(nil)
        let service = MockLaunchDarklyService()
        given(service).identify(.any, configuration: .any).willProduce { ldContext, _ in
            identified.withLock { $0 = ldContext }
            return DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expected = #"""
            {"_meta":{"privateAttributes":["email"]},"address":{"city":"Oslo"},"beta":true,"email":"ada@example.com",\#
            "key":"user-1","kind":"user","name":"Ada","plan":"pro","ratio":0.25,"seats":3,"tags":["a","b"]}
            """#

        try await withTestContainer {
            Container.launchDarklyService.register { service }
            let sut = LaunchDarklyVendor(configuration: configuration)

            try await sut.start(for: context).execute()
        }

        // As the SDK encodes a context for a flag request: private attributes sent and listed, so
        // LaunchDarkly can evaluate on them and keep them out of what it stores.
        let encoder = JSONEncoder()
        encoder.userInfo[LDContext.UserInfoKeys.includePrivateAttributes] = true
        encoder.userInfo[LDContext.UserInfoKeys.redactAttributes] = false
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let ldContext = try #require(identified.withLock { $0 })
        let actual = try #require(String(data: try encoder.encode(ldContext), encoding: .utf8))
        #expect(actual == expected)
    }

    @Test("A context's private attributes are redacted from the LDContext's analytics encoding")
    func privateAttributesRedactedFromEvents() async throws {
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: ["email": .string("ada@example.com"), "plan": .string("pro"), "privateAttributes": .list([.string("email"), .int(3)])]
        )
        let identified = Mutex<LDContext?>(nil)
        let service = MockLaunchDarklyService()
        given(service).identify(.any, configuration: .any).willProduce { ldContext, _ in
            identified.withLock { $0 = ldContext }
            return DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expected = #"{"_meta":{"redactedAttributes":["email"]},"key":"user-1","kind":"user","plan":"pro"}"#

        try await withTestContainer {
            Container.launchDarklyService.register { service }
            let sut = LaunchDarklyVendor(configuration: configuration)

            try await sut.start(for: context).execute()
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let ldContext = try #require(identified.withLock { $0 })
        let actual = try #require(String(data: try encoder.encode(ldContext), encoding: .utf8))
        #expect(actual == expected)
    }

    @Test("kind, name and anonymous attributes set the LDContext's own fields, and a key attribute stands in for a missing targeting key")
    func metaAttributes() async throws {
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let context = EvaluationContext(
            attributes: ["key": .string("org-9"), "kind": .string("organization"), "name": .string("Acme"), "anonymous": .bool(true)]
        )
        let identified = Mutex<LDContext?>(nil)
        let service = MockLaunchDarklyService()
        given(service).identify(.any, configuration: .any).willProduce { ldContext, _ in
            identified.withLock { $0 = ldContext }
            return DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expected = #"{"anonymous":true,"key":"org-9","kind":"organization","name":"Acme"}"#

        try await withTestContainer {
            Container.launchDarklyService.register { service }
            let sut = LaunchDarklyVendor(configuration: configuration)

            try await sut.start(for: context).execute()
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let ldContext = try #require(identified.withLock { $0 })
        let actual = try #require(String(data: try encoder.encode(ldContext), encoding: .utf8))
        #expect(actual == expected)
    }

    @Test("A context with no key is an anonymous user with a key the SDK generates")
    func anonymousContext() async throws {
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let identified = Mutex<LDContext?>(nil)
        let service = MockLaunchDarklyService()
        given(service).identify(.any, configuration: .any).willProduce { ldContext, _ in
            identified.withLock { $0 = ldContext }
            return DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expectedKind: LDValue? = "user"
        let expectedAnonymous: LDValue? = true

        try await withTestContainer {
            Container.launchDarklyService.register { service }
            let sut = LaunchDarklyVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext()).execute()
        }

        let ldContext = try #require(identified.withLock { $0 })
        let key = try #require(ldContext.contextKeys()["user"])
        #expect(!key.isEmpty)
        #expect(ldContext.getValue(Reference("kind")) == expectedKind)
        #expect(ldContext.getValue(Reference("anonymous")) == expectedAnonymous)
    }

    @Test(
        "A context LaunchDarkly can't take fails the start work with the SDK's ContextBuilderError and identifies nothing",
        arguments: [
            (EvaluationContext(targetingKey: ""), ContextBuilderError.emptyKey),
            (EvaluationContext(targetingKey: "user-1", attributes: ["kind": .string("multi")]), .requiresMultiBuilder),
            (EvaluationContext(targetingKey: "user-1", attributes: ["kind": .string("kind")]), .invalidKind),
            (EvaluationContext(targetingKey: "user-1", attributes: ["kind": .string("not valid!")]), .invalidKind)
        ]
    )
    func invalidContext(context: EvaluationContext, expected: ContextBuilderError) async throws {
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let service = MockLaunchDarklyService()

        await withTestContainer {
            Container.launchDarklyService.register { service }
            let sut = LaunchDarklyVendor(configuration: configuration)

            await #expect(throws: expected) {
                try await sut.start(for: context).execute()
            }
        }

        verify(service).identify(.any, configuration: .any).called(.never)
    }

    @Test("Each LDValue resolves to the FlagValue its JSON reads as: whole numbers that fit an Int as int, null as nil")
    func variationValues() throws {
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let variations: [String: LDValue] = [
            "bool": .bool(true),
            "whole": .number(3),
            "fraction": .number(0.5),
            "huge": .number(1e20),
            "text": .string("blue"),
            "list": .array([.number(1), .null]),
            "object": .object(["a": .number(1.5), "b": .null]),
            "null": .null
        ]
        let service = MockLaunchDarklyService()
        given(service).variation(forKey: .any).willProduce { key in variations[key] ?? .null }
        let keys = ["bool", "whole", "fraction", "huge", "text", "list", "object", "null"]
        let expected: [FlagValue?] = [
            .bool(true),
            .int(3),
            .double(0.5),
            .double(1e20),
            .string("blue"),
            .list([.int(1), .null]),
            .structure(["a": .double(1.5), "b": .null]),
            nil
        ]

        let actual = withTestContainer {
            Container.launchDarklyService.register { service }
            let sut = LaunchDarklyVendor(configuration: configuration)
            return keys.map { sut.resolve($0, in: EvaluationContext(targetingKey: "ignored")) }
        }

        #expect(actual == expected)
    }

    @Test("A failed identify fails the start work with the service's error")
    func failedIdentifyThrows() async throws {
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let service = MockLaunchDarklyService()
        given(service).identify(.any, configuration: .any).willProduce { _, _ in
            DeferredTask { throw LaunchDarklyStartError.failed }.eraseToAnyUnitOfWork()
        }
        let expected = LaunchDarklyStartError.failed

        await withTestContainer {
            Container.launchDarklyService.register { service }
            let sut = LaunchDarklyVendor(configuration: configuration)

            await #expect(throws: expected) {
                try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
        }
    }

    @Test("Starting sends nothing to the SDK until the work runs")
    func startIsLazy() throws {
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let service = MockLaunchDarklyService()

        withTestContainer {
            Container.launchDarklyService.register { service }
            let sut = LaunchDarklyVendor(configuration: configuration)

            _ = sut.start(for: EvaluationContext(targetingKey: "user-1"))
        }

        verify(service).identify(.any, configuration: .any).called(.never)
    }

    @Test("A start hands the service the configuration the vendor was made with")
    func configurationReachesService() async throws {
        let expected = try LaunchDarklyConfiguration(mobileKey: "mob-key", startWaitTime: .seconds(2), autoEnvAttributes: .enabled)
        let service = MockLaunchDarklyService()
        given(service).identify(.any, configuration: .any).willProduce { _, _ in
            DeferredTask {}.eraseToAnyUnitOfWork()
        }

        try await withTestContainer {
            Container.launchDarklyService.register { service }
            let sut = LaunchDarklyVendor(configuration: expected)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
        }

        verify(service).identify(.any, configuration: .value(expected)).called(.once)
    }

    @Test("A vendor made without a name is named LaunchDarklyVendor")
    func defaultName() throws {
        let configuration = try LaunchDarklyConfiguration(mobileKey: "mob-key")
        let service = MockLaunchDarklyService()
        let expected = "LaunchDarklyVendor"

        let actual = withTestContainer {
            Container.launchDarklyService.register { service }
            return LaunchDarklyVendor(configuration: configuration).name
        }

        #expect(actual == expected)
    }
}

@Suite("LaunchDarklyConfiguration")
struct LaunchDarklyConfigurationTests {
    @Test("An empty mobile key throws emptyMobileKey")
    func emptyMobileKey() {
        let expected = LaunchDarklyConfiguration.InvalidArgument.emptyMobileKey

        #expect(throws: expected) {
            try LaunchDarklyConfiguration(mobileKey: "")
        }
    }

    @Test(
        "A start wait time of zero or less throws nonPositiveStartWait",
        arguments: [Duration.zero, Duration(secondsComponent: 0, attosecondsComponent: -1), .seconds(-5)]
    )
    func nonPositiveStartWait(time: Duration) {
        let expected = LaunchDarklyConfiguration.InvalidArgument.nonPositiveStartWait

        #expect(throws: expected) {
            try LaunchDarklyConfiguration(mobileKey: "mob-key", startWaitTime: time)
        }
    }

    @Test("An empty mobile key is reported before a start wait time of zero")
    func emptyMobileKeyFirst() {
        let expected = LaunchDarklyConfiguration.InvalidArgument.emptyMobileKey

        #expect(throws: expected) {
            try LaunchDarklyConfiguration(mobileKey: "", startWaitTime: .zero)
        }
    }

    @Test(
        "The start wait time reaches the SDK in fractional seconds, down to the smallest positive Duration",
        arguments: [
            (Duration.seconds(5), 5.0),
            (.milliseconds(1_500), 1.5),
            (.milliseconds(1), 0.001),
            (Duration(secondsComponent: 0, attosecondsComponent: 1), 1e-18)
        ]
    )
    func startWaitSeconds(time: Duration, expected: TimeInterval) throws {
        let sut = try LaunchDarklyConfiguration(mobileKey: "mob-key", startWaitTime: time)

        let actual = sut.startWaitSeconds

        #expect(actual == expected)
    }

    @Test("The SDK's configuration carries the mobile key and the choice of environment attributes")
    func ldConfig() throws {
        let sut = try LaunchDarklyConfiguration(mobileKey: "mob-key", autoEnvAttributes: .enabled)
        let expectedKey = "mob-key"

        let actual = sut.ldConfig

        #expect(actual.mobileKey == expectedKey)
        #expect(actual.autoEnvAttributes)
    }
}
#endif
