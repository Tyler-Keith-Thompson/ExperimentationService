import DependencyInjection
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Named after the module, as Container+OFREPVendorClock.swift says.
extension Container {
    /// The session an ``OFREPVendor`` sends its requests over; by default an ephemeral one that
    /// loads every request from the server.
    ///
    /// The vendor keeps its own evaluations and entity tag, so the default session answers
    /// nothing from a cache: Apple's `URLCache` would turn the server's 304 into its stored 200,
    /// and the vendor would read again what it holds. A vendor resolves the session once, when it
    /// is made. Register another to configure timeouts, a proxy or the User-Agent the requests send:
    ///
    /// ```swift
    /// let configuration = URLSessionConfiguration.ephemeral
    /// configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    /// configuration.timeoutIntervalForRequest = 10
    /// let session = URLSession(configuration: configuration)
    /// Container.ofrepVendorSession.register { session }
    /// ```
    ///
    /// The vendor sends over the transport RESTServiceURLSession's
    /// `Container.RESTServiceURLSessionTransport` gives for this session, resolved on its first
    /// request. A test that makes a vendor inside `withTestContainer` must register this factory,
    /// or opt into the default session with `Container.ofrepVendorSession.useProduction()`; a test
    /// whose vendor sends through the real client registers
    /// `Container.RESTServiceURLSessionTransport` too.
    public static let ofrepVendorSession = Factory(scope: .cached) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }
}
