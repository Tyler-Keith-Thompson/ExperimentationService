#if canImport(UnleashProxyClientSwift)
import DependencyInjection
import Foundation
import UnleashProxyClientSwift

// Named after the module, as a library's factories are, so it can't collide with an app's.
extension Container {
    /// The session an ``UnleashVendor``'s SDK client fetches toggles over; by default
    /// `URLSession.shared`, as the SDK's own.
    ///
    /// The SDK asks each fetch to skip the URL cache, so the shared session sends every request
    /// to the Frontend API. Each vendor's service resolves the session once, when it is made.
    /// Register another to configure timeouts or a proxy:
    ///
    /// ```swift
    /// let configuration = URLSessionConfiguration.ephemeral
    /// configuration.timeoutIntervalForRequest = 10
    /// let session = URLSession(configuration: configuration)
    /// Container.unleashPollerSession.register { session }
    /// ```
    ///
    /// A test that opts into the SDK's client with `Container.unleashService.useProduction()`
    /// inside `withTestContainer` must register this factory, or it crashes as unregistered; opt
    /// into the shared session with `Container.unleashPollerSession.useProduction()`.
    public static let unleashPollerSession = Factory(scope: .cached) {
        URLSession.shared as any PollerSession
    }
}
#endif
