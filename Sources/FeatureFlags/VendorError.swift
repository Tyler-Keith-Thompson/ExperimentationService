/// The error a ``Vendor`` throws when it can't resolve a flag.
public enum VendorError: Error, Hashable, Sendable {
    /// The vendor has no values yet, such as before its first fetch finishes.
    case notReady
    /// The vendor's service is unreachable, or answered with something the vendor can't read.
    case failed
}
