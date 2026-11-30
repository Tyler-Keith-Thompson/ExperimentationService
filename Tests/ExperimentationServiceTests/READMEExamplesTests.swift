// The README's examples, verbatim, so the README cannot drift from the code.

import ExperimentationService
import Testing

@Suite("README examples")
struct READMEExamplesTests {
    @Test("Usage")
    func usage() {
        let newCheckout = FeatureFlag("new-checkout", default: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        #expect(client.value(of: newCheckout) == true)
    }
}
