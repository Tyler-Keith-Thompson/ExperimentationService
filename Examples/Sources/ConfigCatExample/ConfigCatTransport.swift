#if canImport(ConfigCat)
import Afluent
import Foundation
import Mockable

/// How a ``ConfigCatVendor``'s SDK client reaches ConfigCat's CDN.
///
/// The SDK downloads its config over a URLSession made from the configuration its options give
/// it, so the vendor hands it one whose every request goes through `Container.configCatTransport`.
/// The vendor reads each download's outcome on the way, which is how ``ConfigCatVendor/Failure``
/// can tell a rate limit from a server error: the SDK reports both as an unexpected response.
@Mockable
public protocol ConfigCatTransport: Sendable {
    /// A unit of work that sends `request` and gives ConfigCat's response.
    ///
    /// - Parameter request: The SDK's request for its config, with an `If-None-Match` field once
    ///   it holds a config with an ETag.
    /// - Returns: The work. It throws the transport's error, such as `URLError`, when no response
    ///   comes back; a response with any status is a response.
    func send(_ request: URLRequest) -> any AsynchronousUnitOfWork<ConfigCatHTTPResponse>
}
#endif
