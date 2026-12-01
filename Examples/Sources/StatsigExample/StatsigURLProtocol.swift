#if canImport(Statsig)
import DependencyInjection
import Foundation
import Synchronization

// The SDK's one network seam is the URLSession its options give it, so the vendor makes a session
// with this protocol class first in its configuration's `protocolClasses`. It loads every request
// that session makes through the route's StatsigTransport, and records what each value load came
// to, so the service can say why a load failed. Every request goes through, not only loads: the
// session is the vendor's own, so nothing else uses it, and the SDK follows no redirect rules of
// its own that the transport would have to repeat.
//
// The URL loading system makes a URLProtocol itself, from its class, and hands it nothing but the
// request. So the routes live in a static registry, keyed by the SDK key every request carries in
// its `STATSIG-API-KEY` field: process-wide state, which only a service's init and deinit change.
// A service registers its route when it is made and removes it when released; one vendor per SDK
// key.

/// Loads the SDK's requests through the ``StatsigRoute`` registered for their SDK key.
final class StatsigURLProtocol: URLProtocol {
    private static let routes = Mutex<[String: StatsigRoute]>([:])

    private let loading = Mutex<Task<Void, Never>?>(nil)

    /// Sends requests for `route`'s SDK key through it, from now on.
    static func register(_ route: StatsigRoute) {
        routes.withLock { $0[route.sdkKey] = route }
    }

    /// Stops sending through `route`, unless another route has since taken its SDK key.
    static func unregister(_ route: StatsigRoute) {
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
        let request = request.withBodyRead
        let delivery = Delivery(urlProtocol: self, client: client)
        guard let sdkKey = request.value(forHTTPHeaderField: "STATSIG-API-KEY"),
              let route = Self.routes.withLock({ $0[sdkKey] })
        else {
            // The vendor that made this client is gone, and shut it down: nothing should send. Its
            // final events fail here, and the SDK keeps them for the next client with its key.
            delivery.fail(URLError(.cancelled))
            return
        }
        let isLoad = request.url?.lastPathComponent == "initialize"
        // This runs on the URL loading system's thread, and the task below is unstructured, so
        // neither carries the container the service was made in: both put the route's back, so a
        // transport resolving its own dependencies resolves them there rather than in the default.
        let exchange = withContainer(route.container) {
            route.transport.send(request)
        }
        loading.withLock { loading in
            // The task holds `exchange` until its catch has run; StatsigURLProtocolTests'
            // sessionCancellation knows the protocol is done when the exchange is released.
            loading = Task {
                await withContainer(route.container) {
                    do {
                        let response = try await exchange.execute()
                        if isLoad {
                            route.record(.responded(statusCode: response.response.statusCode))
                        }
                        delivery.deliver(response)
                    } catch where Task.isCancelled {
                        // The SDK cancelled the request (stopLoading); it hears so from its own
                        // session, so this records and delivers nothing. A cancellation the
                        // transport throws while the session still waits is its failure, and is
                        // delivered below, or the request would hang until its timeout.
                    } catch {
                        if isLoad {
                            route.record(.unreachable)
                        }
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

    func deliver(_ response: StatsigHTTPResponse) {
        client?.urlProtocol(urlProtocol, didReceive: response.response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(urlProtocol, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(urlProtocol)
    }

    func fail(_ error: any Error) {
        client?.urlProtocol(urlProtocol, didFailWithError: error)
    }
}

extension URLRequest {
    /// The request with its body as `httpBody`: a body reaches a URLProtocol as a stream, which a
    /// transport would have to read itself.
    fileprivate var withBodyRead: URLRequest {
        guard httpBody == nil, let stream = httpBodyStream else {
            return self
        }
        var request = self
        request.httpBody = Data(reading: stream)
        return request
    }
}

extension Data {
    /// Everything `stream` holds, read to its end.
    fileprivate init(reading stream: InputStream) {
        self.init()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else {
                return
            }
            append(buffer, count: count)
        }
    }
}
#endif
