extension FlagClient {
    /// Gets every vendor ready to answer for `context`, all at once, and returns when each has
    /// answered or failed to.
    ///
    /// A server that evaluates for a different context on each request awaits it before it
    /// evaluates, so a vendor that fetches values per context, such as `OFREPVendor`, answers
    /// rather than leaving the flag at its default. Vendors that answer for any context return at
    /// once. It never throws: a vendor that couldn't get ready throws from its resolve as before,
    /// and the flag has the next vendor's answer or its default.
    ///
    /// Cancelling the task that awaits it returns at once, with each vendor's fetch carrying on in
    /// the background, so a server can bound the wait with a timeout and evaluate with whatever
    /// has arrived.
    ///
    /// ```swift
    /// func checkoutPage(for context: EvaluationContext, client: FlagClient) async -> String {
    ///     await client.prepare(for: context)
    ///     return client.value(of: FeatureFlag("checkout-layout", default: "classic"), in: context)
    /// }
    /// ```
    ///
    /// - Parameter context: Who and what flags are about to be evaluated for.
    /// - Complexity: One ``Vendor/prepare(for:)`` per vendor, run concurrently.
    public func prepare(for context: EvaluationContext) async {
        await withTaskGroup { group in
            for vendor in vendors {
                group.addTask { await vendor.prepare(for: context) }
            }
        }
    }
}
