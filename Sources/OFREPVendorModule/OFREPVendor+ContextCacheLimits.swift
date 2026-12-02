extension OFREPVendor {
    /// How many contexts other than its own an ``OFREPVendor`` keeps evaluations for, and how
    /// long it answers with one before fetching it again.
    ///
    /// A server that evaluates for each request's context keeps the evaluations of its most
    /// recently used subjects: past `countLimit`, the least recently used context's are dropped,
    /// and its next resolve fetches them again. A context whose fetch is in flight is never
    /// dropped, so while every context kept is fetching, the vendor keeps more than `countLimit`
    /// until one finishes. Make `countLimit` larger than the number of subjects served at once,
    /// since each one dropped costs a request when it comes back.
    ///
    /// A context resolved `maxAge` or more after its last fetch is fetched again in the background
    /// while the vendor answers with what it has, so contexts no request asks for are never
    /// fetched again. A failed fetch counts as a fetch: a context whose fetch failed throws, or
    /// answers with the values it had, until it is resolved `maxAge` after the failed request was
    /// sent. `prepare(for:)` applies `maxAge` to the vendor's own context too.
    ///
    /// ```swift
    /// let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10_000, maxAge: .seconds(30))
    /// let vendor = OFREPVendor(baseURL: flagsServer, contextCacheLimits: limits)
    /// ```
    public struct ContextCacheLimits: Hashable, Sendable {
        /// The most contexts other than the vendor's own whose evaluations it keeps.
        public let countLimit: Int
        /// How long after a context's last fetch, successful or not, the vendor fetches it again,
        /// the next time it is resolved.
        public let maxAge: Duration

        /// The limits a vendor has unless it is given others: 1,000 contexts, each fetched again
        /// after a minute.
        public static let `default` = Self(validCountLimit: 1_000, maxAge: .seconds(60))

        /// Limits of `countLimit` contexts, each fetched again `maxAge` after its last fetch.
        ///
        /// - Parameters:
        ///   - countLimit: The most contexts other than the vendor's own whose evaluations it keeps.
        ///   - maxAge: How long after a context's last fetch the vendor fetches it again.
        /// - Throws: ``InvalidContextCacheLimits/nonPositiveCountLimit`` when `countLimit` is zero
        ///   or less, else ``InvalidContextCacheLimits/nonPositiveMaxAge`` when `maxAge` is zero or
        ///   less.
        public init(countLimit: Int, maxAge: Duration) throws(InvalidContextCacheLimits) {
            guard countLimit > 0 else {
                throw .nonPositiveCountLimit
            }
            guard maxAge > .zero else {
                throw .nonPositiveMaxAge
            }
            self.init(validCountLimit: countLimit, maxAge: maxAge)
        }

        private init(validCountLimit: Int, maxAge: Duration) {
            countLimit = validCountLimit
            self.maxAge = maxAge
        }
    }
}
