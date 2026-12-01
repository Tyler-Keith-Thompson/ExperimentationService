#if canImport(PostHog)
import DependencyInjection
import Synchronization

/// Where one service's `/flags` requests go, and what the latest of them came to.
final class FlagsRoute: Sendable {
    /// The project token the SDK sends in each `/flags` request's body, as `api_key`.
    let projectToken: String
    /// The transport the requests go through.
    let transport: any PostHogTransport
    /// The container current when the route was made, which the transport's work runs in.
    let container: Container
    private let latest = Mutex<FlagsExchange?>(nil)

    init(projectToken: String, transport: any PostHogTransport) {
        self.projectToken = projectToken
        self.transport = transport
        // The URL loading system calls FlagsURLProtocol on its own thread, outside any container,
        // so the route keeps the one its service was resolved in for the transport to resolve
        // its own dependencies in.
        container = Container.current
    }

    /// What the latest `/flags` request came to, or `nil` before the first.
    var latestExchange: FlagsExchange? {
        latest.withLock { $0 }
    }

    /// Records what a `/flags` request came to.
    func record(_ exchange: FlagsExchange) {
        latest.withLock { $0 = exchange }
    }
}

/// What a `/flags` request came to.
enum FlagsExchange: Hashable, Sendable {
    /// A response with this status.
    case responded(statusCode: Int)
    /// No response.
    case unreachable
}
#endif
