#if canImport(PostHog)
import Afluent
import DependencyInjection
import Foundation

/// Sends the SDK's `/flags` requests over a URLSession.
struct _PostHogTransport: PostHogTransport {
    let session: URLSession

    func send(_ request: URLRequest) -> any AsynchronousUnitOfWork<PostHogHTTPResponse> {
        session.deferredDataTask(for: request)
            .tryMap { data, response in
                // An HTTP(S) request always gets an HTTPURLResponse; anything else is no answer.
                guard let response = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                return PostHogHTTPResponse(response: response, body: data)
            }
            .eraseToAnyUnitOfWork()
    }
}

// Named after the module, as a library's factories are, so it can't collide with an app's.
extension Container {
    /// How each ``PostHogVendor``'s SDK instance reaches PostHog's `/flags` endpoint; by default
    /// over `URLSession.shared`.
    ///
    /// Each vendor's service resolves it once, when it is made. To send through a session with its
    /// own timeouts or proxy, register a ``PostHogTransport`` of your own before making the vendor.
    ///
    /// A test that opts into the SDK with `Container.postHogService.useProduction()` inside
    /// `withTestContainer` must register this factory, or it crashes as unregistered; register a
    /// `MockPostHogTransport` that answers with recorded responses.
    public static let postHogTransport = Factory(scope: .cached) {
        _PostHogTransport(session: .shared) as any PostHogTransport
    }
}
#endif
