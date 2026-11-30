/// The error a ``Vendor`` throws when it can't resolve a flag, such as when its service is
/// unreachable or answers with something it can't read.
public struct VendorError: Error, Hashable, Sendable {
    public init() {}
}
