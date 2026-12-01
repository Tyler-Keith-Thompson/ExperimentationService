#if canImport(Statsig)
extension StatsigVendor {
    /// Where the vendor's values stand after its latest load.
    public enum Status: Hashable, Sendable {
        /// No start has finished: resolving throws `VendorError.notReady`.
        case notLoaded
        /// The latest load gave the values for the current user.
        case ready
        /// The latest load failed, and the SDK holds no values for the user: resolving throws
        /// `VendorError.failed`.
        case failed(Failure)
        /// The latest load failed, and the vendor answers with the values the SDK still holds for
        /// the user, from an earlier load or the cache a previous launch left.
        case stale(Failure)
    }
}
#endif
