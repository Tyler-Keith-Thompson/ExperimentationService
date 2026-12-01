#if canImport(Split)
import Foundation

/// A request the proxy received.
struct ProxyRequest: Sendable {
    /// The method, such as `GET`.
    let method: String
    /// The path and query, as the request line gives them.
    let uri: String
    /// The header fields, in order.
    let headerFields: [(String, String)]
    /// The body, empty for none.
    let body: Data
}
#endif
