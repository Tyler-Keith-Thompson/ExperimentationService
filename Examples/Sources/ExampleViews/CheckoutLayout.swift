import FeatureFlags

/// The variants of the checkout layout experiment: the layout the example screen says the checkout
/// uses.
public enum CheckoutLayout: String, CaseIterable, Codable, FlagValueConvertible, Sendable {
    /// The layout the checkout has today, which a subject gets when no vendor assigns a variant.
    case control
    /// Every step of the checkout on one page.
    case singlePage
    /// One step of the checkout per page.
    case stepped
}
