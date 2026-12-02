import Clocks

/// How long a server asked an ``OFREPVendor`` to wait before its next request, with a 429's or a
/// 5xx's `Retry-After`, and the failure that asked.
struct Hold: Sendable {
    /// The earliest the vendor sends again, for any context.
    var until: AnyClock<Duration>.Instant
    var failure: OFREPVendor.Failure
}
