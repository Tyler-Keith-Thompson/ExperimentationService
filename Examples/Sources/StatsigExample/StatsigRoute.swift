#if canImport(Statsig)
import DependencyInjection
import Synchronization

/// Where one service's SDK requests go, and what the latest of its loads came to.
final class StatsigRoute: Sendable {
    /// The SDK key the SDK sends in each request's `STATSIG-API-KEY` header field.
    let sdkKey: String
    /// The transport the requests go through.
    let transport: any StatsigTransport
    /// The container current when the route was made, which the transport's work runs in.
    let container: Container
    private let latest = Mutex<LoadExchange?>(nil)

    init(sdkKey: String, transport: any StatsigTransport) {
        self.sdkKey = sdkKey
        self.transport = transport
        // The URL loading system calls StatsigURLProtocol on its own thread, outside any
        // container, so the route keeps the one its service was resolved in for the transport to
        // resolve its own dependencies in.
        container = Container.current
    }

    /// What the latest `/v1/initialize` request came to, or `nil` when none has been sent since
    /// ``beginLoad()``.
    var latestExchange: LoadExchange? {
        latest.withLock { $0 }
    }

    /// Forgets what earlier loads came to, so a load that sends nothing doesn't read one of theirs.
    func beginLoad() {
        latest.withLock { $0 = nil }
    }

    /// Records what a `/v1/initialize` request came to.
    func record(_ exchange: LoadExchange) {
        latest.withLock { $0 = exchange }
    }
}

/// What a `/v1/initialize` request came to.
enum LoadExchange: Hashable, Sendable {
    /// A response with this status.
    case responded(statusCode: Int)
    /// No response.
    case unreachable
}
#endif
