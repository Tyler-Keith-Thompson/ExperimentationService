#if canImport(Split)
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import Split

// The SDK's one network seam is the endpoints its configuration names: it sends over a URLSession
// it makes itself from URLSessionConfiguration.default, which no protocol class registered with
// URLProtocol reaches, and its own HTTP client can be swapped only from inside its module. So each
// service runs this reverse proxy on the loopback interface, names it as every endpoint, and the
// proxy sends each request on to Split through the service's transport.
//
// swift-nio parses and writes the HTTP, rather than a parser written here; Network.framework
// would serve a socket but leave the protocol to this file. Only 127.0.0.1 is bound, so nothing
// off the device reaches it, and App Transport Security doesn't apply to an IP address, so plain
// HTTP to it needs no exception in an app's Info.plist.

/// A loopback HTTP server that sends each request on to Split through the route its path names.
final class SplitReverseProxy: Sendable {
    private typealias Connection = NIOAsyncChannel<HTTPServerRequestPart, HTTPServerResponsePart>

    /// The port the proxy listens on, at 127.0.0.1.
    let port: Int
    private let server: NIOAsyncChannel<Connection, Never>
    private let serving: Task<Void, Never>

    private init(port: Int, server: NIOAsyncChannel<Connection, Never>, serving: Task<Void, Never>) {
        self.port = port
        self.server = server
        self.serving = serving
    }

    /// A proxy listening on a port of the system's choosing, sending requests by `routes`.
    ///
    /// - Throws: ``SplitVendor/Failure/unreachable`` when it can't listen.
    static func start(routing routes: SplitRouteTable) async throws(SplitVendor.Failure) -> SplitReverseProxy {
        let server: NIOAsyncChannel<Connection, Never>
        do {
            server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
                .bind(host: "127.0.0.1", port: 0) { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                        return try Connection(wrappingChannelSynchronously: channel)
                    }
                }
        } catch {
            throw .unreachable
        }
        guard let port = server.channel.localAddress?.port else {
            server.channel.close(promise: nil)
            throw .unreachable
        }
        // Holds the server and the routes, not the proxy, whose owner stops it.
        let serving = Task<Void, Never> {
            _ = try? await server.executeThenClose { connections in
                try await withThrowingDiscardingTaskGroup { group in
                    for try await connection in connections {
                        group.addTask {
                            try? await serve(connection, routes: routes)
                        }
                    }
                }
            }
        }
        return SplitReverseProxy(port: port, server: server, serving: serving)
    }

    /// The SDK's endpoints for a client whose requests go through `route`.
    func endpoints(for route: SplitRoute) -> ServiceEndpoints {
        let base = "http://127.0.0.1:\(port)/\(route.id)"
        return ServiceEndpoints.builder()
            .set(sdkEndpoint: "\(base)/sdk")
            .set(eventsEndpoint: "\(base)/events")
            .set(authServiceEndpoint: "\(base)/auth")
            .set(streamingServiceEndpoint: "\(base)/streaming")
            .set(telemetryServiceEndpoint: "\(base)/telemetry")
            .build()
    }

    /// Whether the proxy still listens.
    var isListening: Bool {
        server.channel.isActive
    }

    /// Stops listening, and closes every connection, answering nothing more.
    func stop() {
        serving.cancel()
        server.channel.close(promise: nil)
    }

    /// Answers the requests on `connection`, one at a time, until the client closes it.
    private static func serve(_ connection: Connection, routes: SplitRouteTable) async throws {
        try await connection.executeThenClose { inbound, outbound in
            var head: HTTPRequestHead?
            var body = ByteBuffer()
            for try await part in inbound {
                switch part {
                case .head(let requestHead):
                    head = requestHead
                    body.clear()
                case .body(var chunk):
                    body.writeBuffer(&chunk)
                case .end:
                    guard let requestHead = head else {
                        return
                    }
                    let request = ProxyRequest(
                        method: requestHead.method.rawValue,
                        uri: requestHead.uri,
                        headerFields: requestHead.headers.map { ($0.name, $0.value) },
                        body: Data(body.readableBytesView)
                    )
                    // No answer closes the connection, which the SDK hears as a network failure.
                    guard let response = await routes.respond(to: request) else {
                        return
                    }
                    var headers = HTTPHeaders(response.headerFields)
                    headers.replaceOrAdd(name: "Content-Length", value: String(response.body.count))
                    let responseHead = HTTPResponseHead(
                        version: requestHead.version,
                        status: HTTPResponseStatus(statusCode: response.statusCode),
                        headers: headers
                    )
                    try await outbound.write(.head(responseHead))
                    try await outbound.write(.body(.byteBuffer(ByteBuffer(bytes: response.body))))
                    try await outbound.write(.end(nil))
                }
            }
        }
    }
}
#endif
