#if canImport(ConfigCat)
import DependencyInjection
import Foundation
import Synchronization

// The SDK's one network seam is the URLSessionConfiguration its options give it, so the vendor
// gives it one with this protocol class first in `protocolClasses`. It loads every request the
// SDK's session makes through the route's ConfigCatTransport, and records what each came to, so
// the service can say why a load failed. The SDK sends nothing but config downloads, and follows
// the config's own redirects to another CDN host itself, so every request goes through.
//
// The URL loading system makes a URLProtocol itself, from its class, and hands it nothing but the
// request. So the routes live in a static registry, keyed by the SDK key every request carries in
// its path: process-wide state, which only a service's loads and deinit change. A service registers
// its route when it makes its client and removes it when released. The SDK keeps one client per
// key, and a service makes one only while no other client holds the key, so one route per key.

/// Loads the SDK's requests through the ``ConfigCatRoute`` registered for their SDK key.
final class ConfigCatURLProtocol: URLProtocol {
    private static let routes = Mutex<[String: ConfigCatRoute]>([:])

    private let loading = Mutex<Task<Void, Never>?>(nil)

    /// Sends requests for `route`'s SDK key through it, from now on.
    static func register(_ route: ConfigCatRoute) {
        routes.withLock { $0[route.sdkKey] = route }
    }

    /// Stops sending through `route`, unless another route has since taken its SDK key.
    static func unregister(_ route: ConfigCatRoute) {
        routes.withLock { routes in
            if routes[route.sdkKey] === route {
                routes[route.sdkKey] = nil
            }
        }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let request = request
        let delivery = Delivery(urlProtocol: self, client: client)
        guard let sdkKey = request.url?.configCatSDKKey,
              let route = Self.routes.withLock({ $0[sdkKey] })
        else {
            // The vendor that made this client is gone, and closed it: nothing should send.
            delivery.fail(URLError(.cancelled))
            return
        }
        // This runs on the URL loading system's thread, and the task below is unstructured, so
        // neither carries the container the service was made in: both put the route's back, so a
        // transport resolving its own dependencies resolves them there rather than in the default.
        let exchange = withContainer(route.container) {
            route.transport.send(request)
        }
        loading.withLock { loading in
            loading = Task {
                await withContainer(route.container) {
                    do {
                        let response = try await exchange.execute()
                        route.record(.responded(statusCode: response.response.statusCode))
                        delivery.deliver(response)
                    } catch where Task.isCancelled {
                        // The session cancelled the request (stopLoading); the SDK hears so from
                        // its own session, so this records and delivers nothing. A cancellation
                        // the transport throws while the session still waits is its failure, and is
                        // delivered below, or the request would hang until its timeout.
                    } catch {
                        route.record(.unreachable)
                        delivery.fail(error)
                    }
                }
            }
        }
    }

    override func stopLoading() {
        loading.withLock { $0?.cancel() }
    }
}

// @unchecked because neither URLProtocol nor its client is marked Sendable. The URL loading system
// takes a client's callbacks from any thread, and this sends each request's once: a response and
// its body, or an error.
/// A request's protocol and its client, for the task that loads it to answer through.
private struct Delivery: @unchecked Sendable {
    let urlProtocol: URLProtocol
    let client: (any URLProtocolClient)?

    func deliver(_ response: ConfigCatHTTPResponse) {
        client?.urlProtocol(urlProtocol, didReceive: response.response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(urlProtocol, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(urlProtocol)
    }

    func fail(_ error: any Error) {
        client?.urlProtocol(urlProtocol, didFailWithError: error)
    }
}

extension URL {
    /// The SDK key of a config download: what lies between `/configuration-files/` and the
    /// config's file name, slashes included.
    fileprivate var configCatSDKKey: String? {
        let components = pathComponents
        guard let start = components.firstIndex(of: "configuration-files"),
              components.index(after: start) < components.index(before: components.endIndex)
        else {
            return nil
        }
        return components[components.index(after: start) ..< components.index(before: components.endIndex)]
            .joined(separator: "/")
    }
}
#endif
