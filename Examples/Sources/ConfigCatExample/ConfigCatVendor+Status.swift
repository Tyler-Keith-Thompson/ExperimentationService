#if canImport(ConfigCat)
extension ConfigCatVendor {
    /// Where the vendor's config stands after its latest load.
    public enum Status: Hashable, Sendable {
        /// No start has finished: resolving throws `VendorError.notReady`.
        case notLoaded
        /// The latest load gave the config, or found the one held still current.
        case ready
        /// The latest load failed, and the SDK holds no config: resolving throws
        /// `VendorError.failed`.
        case failed(Failure)
        /// The latest load failed, and the vendor answers from the config an earlier load gave.
        case stale(Failure)
    }
}
#endif
