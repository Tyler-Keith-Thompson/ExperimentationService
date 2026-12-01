#if canImport(Split)
import Afluent
import DependencyInjection
import Foundation

/// Where one SDK client's requests go, and how the load that made the client came out.
final class SplitRoute: Sendable {
    /// The path segment the client's endpoints start with, which the proxy routes by.
    let id = UUID().uuidString
    /// The transport the requests go through.
    let transport: any SplitTransport
    /// The container the transport's work runs in.
    let container: Container
    /// Sent once the client's handlers are in place; the proxy holds the client's requests until
    /// then, so the SDK can't be ready before anyone listens.
    let opened = SingleValueSubject<Void>()
    /// Sent once: `nil` when the SDK says it's ready, the first failure a definitions request came
    /// to, or ``SplitVendor/Failure/timedOut`` at the load's deadline.
    let outcome = SingleValueSubject<SplitVendor.Failure?>()

    init(transport: any SplitTransport, container: Container) {
        self.transport = transport
        self.container = container
    }

    /// Lets the client's requests through.
    func open() {
        try? opened.send()
    }

    /// Records that the SDK is ready.
    func ready() {
        try? outcome.send(nil)
    }

    /// Records that the client wasn't ready by its load's deadline.
    func expire() {
        try? outcome.send(.timedOut)
    }

    /// Records what a request for definitions, `/splitChanges` or `/memberships`, came to.
    func record(_ exchange: DefinitionsExchange) {
        if let failure = SplitVendor.Failure(exchange) {
            try? outcome.send(failure)
        }
    }
}

/// What a request for definitions came to.
enum DefinitionsExchange: Hashable, Sendable {
    /// A response with this status, whose body is or isn't a JSON object.
    case responded(statusCode: Int, isJSONObject: Bool)
    /// No response within the transport's timeout.
    case timedOut
    /// No response.
    case unreachable
}

extension SplitVendor.Failure {
    /// Why a load whose definitions request came to `exchange` failed, or `nil` when it didn't.
    fileprivate init?(_ exchange: DefinitionsExchange) {
        switch exchange {
        case .responded(200 ..< 300, isJSONObject: true): return nil
        // The SDK fails a success it can't decode, and retries it for ever.
        case .responded(200 ..< 300, isJSONObject: false): self = .malformedResponse
        case .responded(401, _), .responded(403, _): self = .unauthorized
        case .responded(429, _): self = .rateLimited
        case .responded(500 ..< 600, _): self = .serverError
        case .responded: self = .unexpectedStatus
        case .timedOut: self = .timedOut
        case .unreachable: self = .unreachable
        }
    }
}
#endif
