#if canImport(Split)
import Afluent
import DependencyInjection
import Foundation

/// Sends the SDK's requests over a URLSession.
struct _SplitTransport: SplitTransport {
    let session: URLSession

    func send(_ request: URLRequest) -> any AsynchronousUnitOfWork<SplitHTTPResponse> {
        session.deferredDataTask(for: request)
            .tryMap { data, response in
                // An HTTP(S) request always gets an HTTPURLResponse; anything else is no answer.
                guard let response = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                return SplitHTTPResponse(response: response, body: data)
            }
            .eraseToAnyUnitOfWork()
    }
}

// Named after the module, as a library's factories are, so it can't collide with an app's.
extension Container {
    /// How each ``SplitVendor``'s SDK clients reach Split; by default over
    /// `URLSession.shared`.
    ///
    /// Each vendor's service resolves it once, when it is made. To send through a session with its
    /// own timeouts, proxy or certificate pinning, register a ``SplitTransport`` of your own
    /// before making the vendor.
    ///
    /// A test that opts into the SDK with `Container.splitService.useProduction()` inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered; register a
    /// `MockSplitTransport` that answers with recorded responses.
    public static let splitTransport = Factory(scope: .cached) {
        _SplitTransport(session: .shared) as any SplitTransport
    }
}
#endif
