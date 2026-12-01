#if canImport(PostHog)
import Afluent
import Foundation
import Mockable

/// How a ``PostHogVendor``'s SDK instance reaches PostHog's `/flags` endpoint.
///
/// The SDK fetches over a URLSession it makes from its configuration, so the vendor hands it a
/// session whose `/flags` requests go through `Container.postHogTransport`. The vendor reads each
/// response's outcome on the way, which is how ``PostHogVendor/Failure`` can say why a load failed:
/// the SDK itself only reports that it did. Its other requests (remote config, events) go out as
/// the SDK sends them.
@Mockable
public protocol PostHogTransport: Sendable {
    /// A unit of work that sends `request` and gives PostHog's response.
    ///
    /// - Parameter request: The SDK's request, with its body.
    /// - Returns: The work. It throws the transport's error, such as `URLError`, when no response
    ///   comes back; a response with any status is a response.
    func send(_ request: URLRequest) -> any AsynchronousUnitOfWork<PostHogHTTPResponse>
}
#endif
