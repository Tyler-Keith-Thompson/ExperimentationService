/// A polling interval of zero or less, which ``OFREPVendor/run(pollingEvery:)`` refuses rather than
/// send requests without pause.
public struct NonPositivePollInterval: Error, Hashable, Sendable {
    /// The error for a polling interval of zero or less.
    public init() {}
}
