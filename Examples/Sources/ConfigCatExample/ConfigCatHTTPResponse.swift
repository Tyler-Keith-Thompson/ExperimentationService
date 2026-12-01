#if canImport(ConfigCat)
import Foundation

/// A response a ``ConfigCatTransport`` got: its status and headers, and its body.
public struct ConfigCatHTTPResponse: Sendable {
    /// The response's status and header fields.
    public let response: HTTPURLResponse
    /// The response's body, decoded from any content coding.
    public let body: Data

    /// A response with `response`'s status and headers, and `body`.
    ///
    /// - Parameters:
    ///   - response: The status and header fields.
    ///   - body: The body.
    public init(response: HTTPURLResponse, body: Data) {
        self.response = response
        self.body = body
    }
}
#endif
