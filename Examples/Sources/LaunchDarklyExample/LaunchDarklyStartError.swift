#if canImport(LaunchDarkly)
/// Why a ``LaunchDarklyVendor``'s start didn't end with flags for its context.
///
/// In every case the SDK keeps the flags it had and keeps trying to connect.
public enum LaunchDarklyStartError: Error, Hashable, Sendable {
    /// The flags didn't arrive within the configuration's start wait time.
    case timedOut
    /// The SDK gave up on the context, as it does for a response it can't recover from.
    case failed
    /// A later start replaced this one before its flags arrived.
    case superseded
}
#endif
