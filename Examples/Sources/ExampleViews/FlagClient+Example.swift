import FeatureFlags
import Foundation
import JSONVendorModule

extension FlagClient {
    /// The client the example apps read from: a `JSONVendor` over the flag document the apps
    /// bundle, under empty in-memory overrides, locks and breakers.
    ///
    /// The document turns the new checkout flag on and assigns the ``CheckoutLayout/singlePage``
    /// variant of the checkout layout experiment.
    ///
    /// - Returns: A new client; each call has overrides, locks and breakers of its own.
    /// - Throws: `MalformedDocument` when the bundled document isn't a JSON object.
    public static func example() throws(MalformedDocument) -> FlagClient {
        // An inline literal rather than a bundled file: Bazel and SwiftPM put resources in
        // different bundles, and JSONVendor takes the bytes either way.
        let document = Data(#"{"new-checkout": true, "checkout-layout": "singlePage"}"#.utf8)
        return FlagClient(vendor: try JSONVendor(document, name: "bundled"))
    }
}
