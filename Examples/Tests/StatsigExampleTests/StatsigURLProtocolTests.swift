// Tests of the URL protocol alone: each registers a route of its own, under an SDK key of its own,
// and sends a `/v1/initialize` request through a URLSession of its own, so it reads what the route
// recorded without the SDK in between, and can be copied into another file and still run.

#if canImport(Statsig)
import Afluent
import DependencyInjection
import Foundation
import Mockable
@testable import StatsigExample
import Testing

@Suite("StatsigURLProtocol", .timeLimit(.minutes(1)))
struct StatsigURLProtocolTests {
    @Test(
        "A cancellation the transport throws while the session still waits fails the request, and records the load as unreachable",
        arguments: [CancellationError() as any Error & Sendable, URLError(.cancelled)]
    )
    func transportCancellation(error: any Error & Sendable) async throws {
        let sdkKey = "client-\(UUID().uuidString)"
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(sdkKey, forHTTPHeaderField: "STATSIG-API-KEY")
        let transport = MockStatsigTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { throw error }.eraseToAnyUnitOfWork()
        }
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [StatsigURLProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.invalidateAndCancel() }
        // The session's request timeout is 60 seconds, past the suite's time limit, so a request
        // left unanswered fails the test rather than timing out.
        let expected = LoadExchange.unreachable

        let actual = await withTestContainer {
            let route = StatsigRoute(sdkKey: sdkKey, transport: transport)
            StatsigURLProtocol.register(route)
            defer { StatsigURLProtocol.unregister(route) }

            await #expect(throws: (any Error).self) {
                try await session.data(for: request)
            }
            return route.latestExchange
        }

        #expect(actual == expected)
    }

    @Test("A request the session cancels records nothing, and the session reports its own cancellation")
    func sessionCancellation() async throws {
        // Lives as long as the transport's work, which the protocol's task holds until it has
        // handled the work's end, so its release says the protocol is done with the request.
        final class Lifetime: Sendable {
            let released: SingleValueSubject<Void>

            init(released: SingleValueSubject<Void>) {
                self.released = released
            }

            deinit {
                try? released.send()
            }
        }
        let sdkKey = "client-\(UUID().uuidString)"
        let url = try #require(URL(string: "https://featureassets.org/v1/initialize"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(sdkKey, forHTTPHeaderField: "STATSIG-API-KEY")
        let sending = SingleValueSubject<Void>()
        let answered = SingleValueSubject<StatsigHTTPResponse>()
        let released = SingleValueSubject<Void>()
        let transport = MockStatsigTransport()
        // The transport waits for an answer that never comes, so its work ends only when the
        // protocol's task is cancelled, with that cancellation.
        given(transport).send(.any).willProduce { _ in
            let lifetime = Lifetime(released: released)
            return DeferredTask {
                _ = lifetime
                try? sending.send()
                return try await answered.execute()
            }
            .eraseToAnyUnitOfWork()
        }
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [StatsigURLProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.invalidateAndCancel() }
        let expectedCode = URLError.Code.cancelled
        let expectedExchange: LoadExchange? = nil

        let actual = try await withTestContainer {
            let route = StatsigRoute(sdkKey: sdkKey, transport: transport)
            StatsigURLProtocol.register(route)
            defer { StatsigURLProtocol.unregister(route) }
            let loading = Task { [request] in try await session.data(for: request) }
            try await sending.execute()

            loading.cancel()
            let failure = await #expect(throws: URLError.self) {
                try await loading.value
            }
            try await released.execute()
            return (code: failure?.code, exchange: route.latestExchange)
        }

        #expect(actual.code == expectedCode)
        #expect(actual.exchange == expectedExchange)
    }
}
#endif
