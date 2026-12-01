#if canImport(ConfigCat)
import DependencyInjection
import Synchronization

/// Where one service's SDK requests go, and what the latest of its downloads came to.
final class ConfigCatRoute: Sendable {
    /// The SDK key the SDK puts in each request's path.
    let sdkKey: String
    /// The transport the requests go through.
    let transport: any ConfigCatTransport
    /// The container current when the route was made, which the transport's work runs in.
    let container: Container
    private let latest = Mutex<DownloadExchange?>(nil)

    init(sdkKey: String, transport: any ConfigCatTransport) {
        self.sdkKey = sdkKey
        self.transport = transport
        // The URL loading system calls ConfigCatURLProtocol on its own thread, outside any
        // container, so the route keeps the one its service was resolved in for the transport to
        // resolve its own dependencies in.
        container = Container.current
    }

    /// What the latest config request came to, or `nil` when none has been sent since
    /// ``beginLoad()``.
    var latestExchange: DownloadExchange? {
        latest.withLock { $0 }
    }

    /// Forgets what earlier loads came to, so a load that sends nothing doesn't read one of theirs.
    func beginLoad() {
        latest.withLock { $0 = nil }
    }

    /// Records what a config request came to.
    func record(_ exchange: DownloadExchange) {
        latest.withLock { $0 = exchange }
    }
}

/// What a config request came to.
enum DownloadExchange: Hashable, Sendable {
    /// A response with this status.
    case responded(statusCode: Int)
    /// No response.
    case unreachable
}
#endif
