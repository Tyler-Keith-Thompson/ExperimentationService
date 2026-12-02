// The registrations of the Showing flags in DebugDrawer article
// (FeatureFlagsDebugDrawer.docc/ShowingFlagsInDebugDrawer.md), copied verbatim. They sit at file
// scope, as LinkerSets records must, in a file of their own: the article's flag module imports
// neither DebugDrawer nor its Feature Flags plugin, whose `FeatureFlag` would make the name
// ambiguous. ShowingFlagsArticleTests reads them. The tests run on the Mac; Linux builds this file
// empty, without DebugDrawer.
#if os(macOS)
import FeatureFlags
import FeatureFlagsDebugDrawer
import LinkerSets

enum CheckoutLayout: String, Codable, CaseIterable, FlagValueConvertible {
    case control, singlePage
}

enum Checkout {
    static let newCheckout = FeatureFlag("new-checkout", default: false)
    static let layout = Experiment("checkout-layout", control: CheckoutLayout.control)

    @LinkerSetEntry(kind: 0x6573_6362)  // "escb"
    static let payments = CircuitBreaker("payments")
}

extension FlagClientProvider.Entry {
    @LinkerSetEntry(kind: 0x6573_666C)  // "esfl"
    static let newCheckout = Self.flag(Checkout.newCheckout, title: "New checkout")

    @LinkerSetEntry(kind: 0x6573_666C)  // "esfl"
    static let checkoutLayout = Self.experiment(Checkout.layout, title: "Checkout layout")
}
#endif
