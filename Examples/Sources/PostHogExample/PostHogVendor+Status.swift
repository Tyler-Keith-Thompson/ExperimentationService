#if canImport(PostHog)
extension PostHogVendor {
    /// Where the vendor's flags stand after its latest start.
    public enum Status: Hashable, Sendable {
        /// No start has finished: resolving throws `VendorError.notReady`.
        case notLoaded
        /// The latest start's load gave the flags for its context.
        case ready
        /// The latest start's load failed, and the SDK holds no flags: resolving throws
        /// `VendorError.failed`.
        case failed(Failure)
        /// The latest start's load failed, and the vendor answers with the flags the SDK still
        /// holds, from an earlier load or the cache a previous launch left.
        case stale(Failure)
    }
}
#endif
