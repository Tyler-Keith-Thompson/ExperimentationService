#if canImport(Statsig)
import Afluent
import Foundation
import Mockable

/// How a ``StatsigVendor``'s SDK client reaches Statsig.
///
/// The SDK sends over the URLSession its options give it, so the vendor hands it a session whose
/// every request goes through `Container.statsigTransport`: value loads (`/v1/initialize`),
/// exposure events (`/v1/rgstr`) and the SDK's error reports. The vendor reads each load's outcome
/// on the way, which is how ``StatsigVendor/Failure`` can say why a load failed: the SDK itself
/// only reports that it did.
@Mockable
public protocol StatsigTransport: Sendable {
    /// A unit of work that sends `request` and gives Statsig's response.
    ///
    /// - Parameter request: The SDK's request, with its body.
    /// - Returns: The work. It throws the transport's error, such as `URLError`, when no response
    ///   comes back; a response with any status is a response.
    func send(_ request: URLRequest) -> any AsynchronousUnitOfWork<StatsigHTTPResponse>
}
#endif
