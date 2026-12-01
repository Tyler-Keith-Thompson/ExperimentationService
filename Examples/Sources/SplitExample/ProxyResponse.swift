#if canImport(Split)
import Foundation

/// A response the proxy sends.
struct ProxyResponse: Sendable {
    /// The status.
    let statusCode: Int
    /// The header fields, without a content length, which the proxy sets.
    let headerFields: [(String, String)]
    /// The body.
    let body: Data

    /// An empty response with `statusCode`.
    init(statusCode: Int) {
        self.statusCode = statusCode
        headerFields = []
        body = Data()
    }

    /// `response` from Split, without the header fields named in `omitted`, lowercased.
    init(_ response: SplitHTTPResponse, omitting omitted: Set<String>) {
        statusCode = response.response.statusCode
        // Sorted, so one response always gives its fields in one order.
        headerFields = response.response.allHeaderFields
            .compactMap { name, value -> (String, String)? in
                guard let name = name as? String, !omitted.contains(name.lowercased()) else { return nil }
                return (name, "\(value)")
            }
            .sorted { $0.0 < $1.0 }
        body = response.body
    }
}
#endif
