#if canImport(Split)
extension SplitVendor {
    /// Where the vendor's values stand after its latest load.
    public enum Status: Hashable, Sendable {
        /// No start has finished: resolving throws `VendorError`.
        case notLoaded
        /// The latest load succeeded.
        case ready
        /// The latest load failed, and no SDK client answers: resolving throws `VendorError`.
        case failed(Failure)
        /// The latest load failed, and the vendor answers from the SDK client an earlier load made.
        case stale(Failure)
    }
}
#endif
