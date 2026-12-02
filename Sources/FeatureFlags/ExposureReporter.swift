import Mockable

/// Where a ``FlagClient`` reports each ``Exposure``: each value of a flag or experiment that app
/// code reads.
///
/// An analytics integration conforms, sending each exposure as an event, so an experiment's
/// results can be joined to the subjects that saw each variant. The client reports every read; a
/// reporter decides which to send, such as only the first of a run of equal exposures.
///
/// ```swift
/// let client = FlagClient(vendor: vendor, reporter: reporter)
/// client.value(of: FeatureFlag("new-checkout", default: false))  // reports one exposure
/// ```
@Mockable
public protocol ExposureReporter: Sendable {
    /// Reports that app code read `exposure`'s value.
    ///
    /// The client calls it synchronously on the reading thread, as part of the read, so keep it
    /// fast: queue the work rather than doing it here.
    ///
    /// - Parameter exposure: The read.
    func report(_ exposure: Exposure)
}
