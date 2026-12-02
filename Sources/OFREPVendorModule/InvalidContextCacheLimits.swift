/// The error ``OFREPVendor/ContextCacheLimits/init(countLimit:maxAge:)`` throws for limits a
/// cache can't keep.
public enum InvalidContextCacheLimits: Error, Hashable, Sendable {
    /// The count limit is zero or less.
    case nonPositiveCountLimit
    /// The maximum age is zero or less.
    case nonPositiveMaxAge
}
