#if canImport(Split)
import Afluent
import Foundation
import Mockable

/// How a ``SplitVendor``'s SDK clients reach Split.
///
/// The SDK sends over a URLSession it makes itself, which nothing outside it can configure, so the
/// vendor points the SDK's endpoints at a reverse proxy of its own, on the loopback interface, which
/// sends every request through `Container.splitTransport` to Split's own address. The vendor reads
/// each definitions request's outcome on the way, which is how ``SplitVendor/Failure`` can tell a
/// rate limit from a server error: the SDK only retries.
@Mockable
public protocol SplitTransport: Sendable {
    /// A unit of work that sends `request` and gives Split's response.
    ///
    /// - Parameter request: The SDK's request, addressed to Split: `/splitChanges` and
    ///   `/memberships/{key}` on `https://sdk.split.io/api`, and impressions, events and
    ///   telemetry on Split's other hosts.
    /// - Returns: The work. It throws the transport's error, such as `URLError`, when no response
    ///   comes back; a response with any status is a response.
    func send(_ request: URLRequest) -> any AsynchronousUnitOfWork<SplitHTTPResponse>
}
#endif
