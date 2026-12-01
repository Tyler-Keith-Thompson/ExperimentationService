extension OFREPVendor {
    /// Where the vendor's values stand after its latest refresh.
    public enum Status: Hashable, Sendable {
        /// No refresh has finished: resolving throws `VendorError.notReady`.
        case notLoaded
        /// The latest refresh got the server's evaluations, or a 304 confirming those it has.
        case ready
        /// The latest refresh failed and no earlier one succeeded: resolving throws
        /// `VendorError.failed`.
        case failed(Failure)
        /// The latest refresh failed, and the vendor answers with the values of the last one that
        /// succeeded.
        case stale(Failure)
    }
}
