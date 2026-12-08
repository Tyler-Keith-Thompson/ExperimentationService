import DependencyInjection
import RESTService
import RESTServiceURLSession

extension OFREPVendor {
    // Computed, so each vendor's client sends through a transport resolved in the container the
    // vendor is made in: a configuration made from a session resolves its transport maker when it
    // is made, and calls it on the first request, so a vendor that never sends makes no transport.
    // No base URL: requests go to the vendor's absolute endpoint, under its base URL, so the
    // header fields a vendor adds reach only its server, as a configuration's defaults would. No
    // userAgent, because the session is where a caller configures requests: RESTService's default
    // User-Agent would replace the one the session's httpAdditionalHeaders set, or URLSession's own.
    /// The configuration of every vendor's client: the transport over the vendor's session.
    static var restServiceConfiguration: RESTServiceConfiguration {
        RESTServiceConfiguration(userAgent: nil, session: Container.ofrepVendorSession())
    }
}
