/// A document a ``JSONVendor`` can't read: bytes that aren't JSON, or JSON whose top level isn't
/// an object.
public struct MalformedDocument: Error, Hashable, Sendable {
    /// The error for a document a ``JSONVendor`` can't read.
    public init() {}
}
