import FeatureFlags

// The flag, experiment and breaker the example screen reads, declared once so the screen, the
// drawer's plugins and the tests name the same ones.

extension CircuitBreaker {
    /// The breaker that shuts off the new checkout while payments misbehave.
    public static let payments = CircuitBreaker("payments")
}

extension FeatureFlag where Value == Bool {
    /// Whether the example screen shows the new checkout; off while ``CircuitBreaker/payments`` is
    /// tripped.
    public static var newCheckout: Self {
        FeatureFlag("new-checkout", default: false)
            .guarded(by: .payments, whenTripped: false)
    }
}

extension Experiment where Variant == CheckoutLayout {
    /// The checkout layout the example screen shows, ``CheckoutLayout/control`` unless a vendor
    /// assigns another.
    public static var checkoutLayout: Self {
        Experiment("checkout-layout", control: .control)
    }
}
