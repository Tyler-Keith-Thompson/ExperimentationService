// Tests of the vendor's own mapping: each stubs MockPostHogService and registers it in its own test
// container, so it can be copied into another file and still run. The SDK isn't set up here;
// PostHogVendorSDKTests runs it.

#if canImport(PostHog)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation
import Mockable
import PostHog
@testable import PostHogExample
import Synchronization
import Testing

@Suite("PostHogVendor", .timeLimit(.minutes(1)))
struct PostHogVendorTests {
    private struct Banner: Codable, Equatable, FlagValueConvertible {
        let title: String
    }

    @Test("Starting sends the targeting key as the distinct ID and the attributes, nulls left out, as person properties")
    func contextReachesSDK() async throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let context = EvaluationContext(
            targetingKey: "user-1",
            attributes: ["plan": .string("pro"), "seats": .int(3), "tags": .list([.string("a")]), "nickname": .null]
        )
        let service = MockPostHogService()
        given(service).identify(distinctId: .any, personProperties: .any, configuration: .any).willProduce { _, _, _ in
            DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expectedDistinctId: String? = "user-1"
        let expectedProperties: [String: FlagValue] = ["plan": .string("pro"), "seats": .int(3), "tags": .list([.string("a")])]

        try await withTestContainer {
            Container.postHogService.register { service }
            let sut = PostHogVendor(configuration: configuration)

            try await sut.start(for: context).execute()
        }

        verify(service)
            .identify(distinctId: .value(expectedDistinctId), personProperties: .value(expectedProperties), configuration: .any)
            .called(.once)
    }

    @Test("Starting for a context with no targeting key sends no distinct ID, for an anonymous person")
    func anonymousContext() async throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()
        given(service).identify(distinctId: .any, personProperties: .any, configuration: .any).willProduce { _, _, _ in
            DeferredTask {}.eraseToAnyUnitOfWork()
        }
        let expectedDistinctId: String? = nil
        let expectedProperties: [String: FlagValue] = [:]

        try await withTestContainer {
            Container.postHogService.register { service }
            let sut = PostHogVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext()).execute()
        }

        verify(service)
            .identify(distinctId: .value(expectedDistinctId), personProperties: .value(expectedProperties), configuration: .any)
            .called(.once)
    }

    @Test("A blank targeting key fails the start work with invalidContext and sends nothing to the SDK", arguments: ["", "  \n"])
    func blankTargetingKey(targetingKey: String) async throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()
        let expected = PostHogVendor.Failure.invalidContext

        await withTestContainer {
            Container.postHogService.register { service }
            let sut = PostHogVendor(configuration: configuration)

            await #expect(throws: expected) {
                try await sut.start(for: EvaluationContext(targetingKey: targetingKey)).execute()
            }
        }

        verify(service).identify(distinctId: .any, personProperties: .any, configuration: .any).called(.never)
    }

    @Test("A failed load fails the start work with the service's failure")
    func failedLoadThrows() async throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()
        given(service).identify(distinctId: .any, personProperties: .any, configuration: .any).willProduce { _, _, _ in
            DeferredTask { throw PostHogVendor.Failure.serverError }.eraseToAnyUnitOfWork()
        }
        let expected = PostHogVendor.Failure.serverError

        await withTestContainer {
            Container.postHogService.register { service }
            let sut = PostHogVendor(configuration: configuration)

            await #expect(throws: expected) {
                try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
        }
    }

    @Test("Starting sends nothing to the SDK until the work runs")
    func startIsLazy() throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()

        withTestContainer {
            Container.postHogService.register { service }
            let sut = PostHogVendor(configuration: configuration)

            _ = sut.start(for: EvaluationContext(targetingKey: "user-1"))
        }

        verify(service).identify(distinctId: .any, personProperties: .any, configuration: .any).called(.never)
    }

    @Test(
        "Resolving throws notReady before a load and failed after a failed one with no flags, and reads the SDK when ready or stale",
        arguments: [
            (PostHogVendor.Status.notLoaded, Result<FlagValue?, VendorError>.failure(.notReady)),
            (.failed(.unreachable), .failure(.failed)),
            (.ready, .success(.bool(true))),
            (.stale(.serverError), .success(.bool(true)))
        ]
    )
    func resolveFollowsStatus(status: PostHogVendor.Status, expected: Result<FlagValue?, VendorError>) throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()
        given(service).status.willReturn(status)
        given(service).value(forKey: .any).willReturn(.bool(true))

        let actual = withTestContainer {
            Container.postHogService.register { service }
            let sut = PostHogVendor(configuration: configuration)
            return Result { () throws(VendorError) in try sut.resolve("new-checkout", in: EvaluationContext()) }
        }

        #expect(actual == expected)
    }

    @Test("A flag the SDK doesn't have resolves to nil, so a client asks its next vendor, then the default")
    func absentFlagFallsThrough() throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()
        given(service).status.willReturn(.ready)
        given(service).value(forKey: .any).willReturn(nil)
        let expectedResolved: FlagValue? = nil
        let expectedNext = FlagEvaluation(value: true, reason: .resolved(by: "bundled"))
        let expectedDefault = FlagEvaluation(value: false, reason: .default)

        let actual = try withTestContainer {
            Container.postHogService.register { service }
            let vendor = PostHogVendor(configuration: configuration)
            let sut = FlagClient(vendors: [vendor, StaticVendor(["retired": .bool(true)], name: "bundled")])
            return (
                resolved: try vendor.resolve("retired", in: EvaluationContext()),
                next: sut.evaluation(of: FeatureFlag("retired", default: false)),
                fallback: sut.evaluation(of: FeatureFlag("unknown", default: false))
            )
        }

        #expect(actual.resolved == expectedResolved)
        #expect(actual.next == expectedNext)
        #expect(actual.fallback == expectedDefault)
    }

    @Test("A payload reads as the type asked for, and one of another shape throws TypeMismatch")
    func payloadTypes() throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()
        given(service).status.willReturn(.ready)
        given(service).payload(forKey: .any).willReturn(.structure(["title": .string("Spring sale")]))
        let expected: Banner? = Banner(title: "Spring sale")

        try withTestContainer {
            Container.postHogService.register { service }
            let sut = PostHogVendor(configuration: configuration)

            let actual = try sut.payload(of: "spring-banner", as: Banner.self)

            #expect(actual == expected)
            #expect(throws: TypeMismatch()) {
                try sut.payload(of: "spring-banner", as: Int.self)
            }
        }
    }

    @Test(
        "A payload reads as nil when the flag has none, and while resolving would throw",
        arguments: [
            (PostHogVendor.Status.ready, FlagValue?.none),
            (.notLoaded, .some(.int(3))),
            (.failed(.serverError), .some(.int(3)))
        ]
    )
    func payloadAbsent(status: PostHogVendor.Status, payload: FlagValue?) throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()
        given(service).status.willReturn(status)
        given(service).payload(forKey: .any).willReturn(payload)
        let expected: Int? = nil

        let actual = try withTestContainer {
            Container.postHogService.register { service }
            let sut = PostHogVendor(configuration: configuration)
            return try sut.payload(of: "limit", as: Int.self)
        }

        #expect(actual == expected)
    }

    @Test("The vendor's status is the service's")
    func statusIsServices() throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()
        given(service).status.willReturn(.stale(.rateLimited))
        let expected = PostHogVendor.Status.stale(.rateLimited)

        let actual = withTestContainer {
            Container.postHogService.register { service }
            return PostHogVendor(configuration: configuration).status
        }

        #expect(actual == expected)
    }

    @Test("A start hands the service the configuration the vendor was made with")
    func configurationReachesService() async throws {
        let host = try #require(URL(string: "https://eu.i.posthog.com"))
        let expected = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()
        given(service).identify(distinctId: .any, personProperties: .any, configuration: .any).willProduce { _, _, _ in
            DeferredTask {}.eraseToAnyUnitOfWork()
        }

        try await withTestContainer {
            Container.postHogService.register { service }
            let sut = PostHogVendor(configuration: expected)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
        }

        verify(service).identify(distinctId: .any, personProperties: .any, configuration: .value(expected)).called(.once)
    }

    @Test("A vendor made without a name is named PostHogVendor")
    func defaultName() throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let configuration = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let service = MockPostHogService()
        let expected = "PostHogVendor"

        let actual = withTestContainer {
            Container.postHogService.register { service }
            return PostHogVendor(configuration: configuration).name
        }

        #expect(actual == expected)
    }
}

@Suite("PostHogConfiguration")
struct PostHogConfigurationTests {
    @Test("An empty or whitespace project token throws emptyProjectToken", arguments: ["", " \t\n"])
    func emptyProjectToken(projectToken: String) throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let expected = PostHogConfiguration.InvalidArgument.emptyProjectToken

        #expect(throws: expected) {
            try PostHogConfiguration(projectToken: projectToken, host: host)
        }
    }

    @Test("A personal API key throws personalAPIKey")
    func personalAPIKey() throws {
        let host = try #require(URL(string: "https://us.i.posthog.com"))
        let expected = PostHogConfiguration.InvalidArgument.personalAPIKey

        #expect(throws: expected) {
            try PostHogConfiguration(projectToken: "phx_personal", host: host)
        }
    }

    @Test("A host with no scheme throws missingURLScheme")
    func missingURLScheme() throws {
        let host = try #require(URL(string: "us.i.posthog.com"))
        let expected = PostHogConfiguration.InvalidArgument.missingURLScheme

        #expect(throws: expected) {
            try PostHogConfiguration(projectToken: "phc_token", host: host)
        }
    }

    @Test("An empty project token is reported before a host with no scheme")
    func emptyProjectTokenFirst() throws {
        let host = try #require(URL(string: "us.i.posthog.com"))
        let expected = PostHogConfiguration.InvalidArgument.emptyProjectToken

        #expect(throws: expected) {
            try PostHogConfiguration(projectToken: "", host: host)
        }
    }

    @Test("The SDK's configuration carries the token and host, loads no flags at setup, and sends /flags through the vendor's protocol")
    func postHogConfig() throws {
        let host = try #require(URL(string: "https://eu.i.posthog.com"))
        let sut = try PostHogConfiguration(projectToken: "phc_token", host: host)
        let expectedToken = "phc_token"
        let expectedHost = host

        let actual = sut.postHogConfig

        let expectedFirstProtocol: ObjectIdentifier? = ObjectIdentifier(FlagsURLProtocol.self)
        let actualFirstProtocol = actual.urlSessionConfiguration?.protocolClasses?.first.map(ObjectIdentifier.init)
        #expect(actual.projectToken == expectedToken)
        #expect(actual.host == expectedHost)
        #expect(!actual.preloadFeatureFlags)
        #expect(!actual.captureApplicationLifecycleEvents)
        #expect(!actual.captureScreenViews)
        #expect(actualFirstProtocol == expectedFirstProtocol)
    }
}
#endif
