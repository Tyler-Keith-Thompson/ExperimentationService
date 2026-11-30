#if canImport(UnleashProxyClientSwift)
import Foundation
import Mockable
import UnleashProxyClientSwift

// The SDK's PollerSession restated, so Mockable generates its double: Mockable mocks a protocol
// it's attached to, and can't be attached to the SDK's. Re-declaring `perform` makes the mock's
// method the one PollerSession requires.

/// The SDK's `PollerSession`, which `Container.unleashPollerSession` gives a
/// client to fetch toggles over.
@Mockable
protocol UnleashPollerSession: PollerSession, Sendable {
    /// Sends `request`, then calls `completionHandler` with the response's body, the response
    /// and the transport's error.
    func perform(_ request: URLRequest, completionHandler: @escaping (Data?, URLResponse?, Error?) -> Void)
}
#endif
