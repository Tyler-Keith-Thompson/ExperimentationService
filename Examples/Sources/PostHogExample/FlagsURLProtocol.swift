#if canImport(PostHog)
import DependencyInjection
import Foundation
import Synchronization

// The SDK's one network seam is the URLSessionConfiguration it makes its session from, so the
// vendor puts this protocol class in that configuration's `protocolClasses`. It loads the SDK's
// `/flags` requests through the route's PostHogTransport and records each outcome, so the service
// can say why a load failed; every other request goes out as the SDK sends it, under the SDK's own
// redirect rules.
//
// The URL loading system makes a URLProtocol itself, from its class, and hands it nothing but the
// request. So the routes live in a static registry, keyed by the project token every `/flags`
// body carries: process-wide state, which only a service's init and deinit change. A service
// registers its route when it is made and removes it when released; one vendor per project token,
// as the SDK keeps one store on disk per token.

/// Loads the SDK's `/flags` requests through the ``FlagsRoute`` registered for their project token.
final class FlagsURLProtocol: URLProtocol {
    private static let routes = Mutex<[String: FlagsRoute]>([:])

    private let loading = Mutex<Task<Void, Never>?>(nil)

    /// Sends `/flags` requests for `route`'s project token through it, from now on.
    static func register(_ route: FlagsRoute) {
        routes.withLock { $0[route.projectToken] = route }
    }

    /// Stops sending through `route`, unless another route has since taken its project token.
    static func unregister(_ route: FlagsRoute) {
        routes.withLock { routes in
            if routes[route.projectToken] === route {
                routes[route.projectToken] = nil
            }
        }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.lastPathComponent == "flags"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let request = request.withBodyRead
        let delivery = Delivery(urlProtocol: self, client: client)
        guard let token = request.postHogProjectToken, let route = Self.routes.withLock({ $0[token] }) else {
            // The vendor that made this SDK instance is gone, and closed it: nothing should send.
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
                    } catch let error where Task.isCancelled || error.isCancellation {
                        // The SDK cancelled the request (stopLoading); it hears so from its own
                        // session, so this records and delivers nothing.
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

    func deliver(_ response: PostHogHTTPResponse) {
        client?.urlProtocol(urlProtocol, didReceive: response.response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(urlProtocol, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(urlProtocol)
    }

    func fail(_ error: any Error) {
        client?.urlProtocol(urlProtocol, didFailWithError: error)
    }
}

extension Error {
    /// Whether the error reports a cancelled request: URLSession throws `URLError(.cancelled)`
    /// where Swift concurrency throws `CancellationError`.
    fileprivate var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}

/// The `api_key` field of a `/flags` body: the project token.
private struct ProjectTokenField: Decodable {
    let apiKey: String

    enum CodingKeys: String, CodingKey {
        case apiKey = "api_key"
    }
}

extension URLRequest {
    /// The request with its body as `httpBody`: an upload task's body reaches a URLProtocol as a
    /// stream, which a transport would have to read itself.
    fileprivate var withBodyRead: URLRequest {
        guard httpBody == nil, let stream = httpBodyStream else {
            return self
        }
        var request = self
        request.httpBody = Data(reading: stream)
        return request
    }

    /// The project token in the body, when the body is a `/flags` request's.
    fileprivate var postHogProjectToken: String? {
        httpBody.flatMap { try? JSONDecoder().decode(ProjectTokenField.self, from: $0).apiKey }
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
