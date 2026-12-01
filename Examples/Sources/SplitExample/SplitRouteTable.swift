#if canImport(Split)
import Afluent
import DependencyInjection
import Foundation
import Synchronization

// The proxy's request handling, apart from its sockets. Each SDK client a load makes gets a route
// of its own, and its endpoints start with the route's ID, so a request from a client the service
// has let go, such as one still retrying after its load failed, finds no route and goes nowhere,
// rather than reaching the transport or counting toward another load.

/// The routes a service's proxy sends requests by, and how it sends them.
final class SplitRouteTable: Sendable {
    // Split's own addresses for each endpoint the proxy stands in for, by the path segment the
    // proxy's endpoints give it. Streaming is off, so it has none.
    private static let upstreams = [
        "sdk": "https://sdk.split.io/api",
        "events": "https://events.split.io/api",
        "auth": "https://auth.split.io/api/v2",
        "telemetry": "https://telemetry.split.io/api/v1"
    ]
    // Fields about this hop alone, which URLSession sets for its own; and the content coding, which
    // it has already decoded.
    private static let hopByHop: Set<String> = [
        "connection", "keep-alive", "proxy-connection", "te", "trailer", "transfer-encoding",
        "upgrade", "host", "content-length", "accept-encoding", "content-encoding"
    ]

    private let routes = Mutex<[String: SplitRoute]>([:])

    /// Sends requests whose path starts with `route`'s ID through it, from now on.
    func register(_ route: SplitRoute) {
        routes.withLock { $0[route.id] = route }
    }

    /// Stops sending requests through `route`.
    func unregister(_ route: SplitRoute) {
        routes.withLock { $0[route.id] = nil }
    }

    /// Stops sending requests through any route.
    func unregisterAll() {
        routes.withLock { $0.removeAll() }
    }

    /// The response to a request the proxy received, sent to Split through its route's transport.
    ///
    /// - Parameter request: The request, as the SDK sent it to the proxy.
    /// - Returns: Split's response; 502 when no response came back, or 504 when it timed out;
    ///   404 for an endpoint the proxy doesn't stand in for; or `nil`, to close the connection
    ///   unanswered, when no route has the request's ID or the proxy is stopping.
    func respond(to request: ProxyRequest) async -> ProxyResponse? {
        guard let target = ProxyTarget(request.uri),
              let route = routes.withLock({ $0[target.routeID] })
        else {
            return nil
        }
        // Held until the client's handlers are in place: a sequence over the subject, as a
        // cancelled wait then ends only itself.
        do {
            for try await _ in route.opened.toAsyncSequence() {}
        } catch {
            return nil
        }
        guard let upstream = target.upstreamURL(Self.upstreams) else {
            return ProxyResponse(statusCode: 404)
        }
        var forwarded = URLRequest(url: upstream)
        forwarded.httpMethod = request.method
        for (name, value) in request.headerFields where !Self.hopByHop.contains(name.lowercased()) {
            forwarded.addValue(value, forHTTPHeaderField: name)
        }
        forwarded.httpBody = request.body.isEmpty ? nil : request.body
        // The proxy serves from an unstructured task, so the route puts back the container its
        // service was made in explicitly, where a transport resolving its own dependencies resolves
        // them, rather than rely on whatever context that task inherited.
        let exchange = withContainer(route.container) {
            route.transport.send(forwarded)
        }
        do {
            let response = try await withContainer(route.container) {
                try await exchange.execute()
            }
            if target.requestsDefinitions {
                route.record(.responded(statusCode: response.response.statusCode, isJSONObject: response.body.isJSONObject))
            }
            return ProxyResponse(response, omitting: Self.hopByHop)
        } catch where Task.isCancelled {
            // The proxy is stopping: its service is gone, and the SDK client with it.
            return nil
        } catch {
            // A cancellation the transport throws while the proxy still runs is its failure: the
            // SDK hears it as a gateway error, rather than waiting on a request no one answers.
            let timedOut = (error as? URLError)?.code == .timedOut
            if target.requestsDefinitions {
                route.record(timedOut ? .timedOut : .unreachable)
            }
            return ProxyResponse(statusCode: timedOut ? 504 : 502)
        }
    }
}

/// Where a request to the proxy goes: its route, and the Split endpoint and path it stands for.
private struct ProxyTarget {
    let routeID: String
    let endpoint: String
    /// The rest of the path, percent-encoded as the SDK sent it.
    let percentEncodedPath: String
    let percentEncodedQuery: String?

    /// The target of `uri`: `/<route ID>/<endpoint>/<path>`, and a query.
    init?(_ uri: String) {
        guard let components = URLComponents(string: uri) else {
            return nil
        }
        let segments = components.percentEncodedPath.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
        // The path starts with a slash, so its first segment is empty.
        guard segments.count == 3 || segments.count == 4, segments[0].isEmpty else {
            return nil
        }
        routeID = String(segments[1])
        endpoint = String(segments[2])
        percentEncodedPath = segments.count == 4 ? String(segments[3]) : ""
        percentEncodedQuery = components.percentEncodedQuery
    }

    /// Whether the request is for feature flag definitions or the key's segments, which a load
    /// waits on.
    var requestsDefinitions: Bool {
        endpoint == "sdk" && (percentEncodedPath.hasPrefix("splitChanges") || percentEncodedPath.hasPrefix("memberships/"))
    }

    /// The address at Split the request stands for, or `nil` for an endpoint not in `upstreams`.
    func upstreamURL(_ upstreams: [String: String]) -> URL? {
        guard let base = upstreams[endpoint], var components = URLComponents(string: base) else {
            return nil
        }
        components.percentEncodedPath += "/" + percentEncodedPath
        components.percentEncodedQuery = percentEncodedQuery
        return components.url
    }
}

extension Data {
    /// Whether the data is a JSON object, as every definitions response is.
    fileprivate var isJSONObject: Bool {
        (try? JSONSerialization.jsonObject(with: self)) is [String: Any]
    }
}
#endif
