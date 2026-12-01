#if canImport(ConfigCat)
extension ConfigCatVendor {
    /// What a ``ConfigCatService`` calls as a load it was asked for runs, which
    /// ``ConfigCatVendor/run()`` times its refreshes by.
    public struct LoadEvents: Sendable {
        /// Called as the load begins, from inside it: a load that never runs calls neither.
        public let began: @Sendable () -> Void
        /// Called as a load that called ``began`` ends, whether or not it failed.
        public let ended: @Sendable () -> Void
    }
}
#endif
