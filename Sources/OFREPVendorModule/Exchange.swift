/// A request an ``OFREPVendor`` sent, and what it came to.
struct Exchange: Sendable {
    var attempt: Attempt
    var outcome: Outcome
}
