import FeatureFlags

/// What the example screen shows.
public enum ExampleViewState: Hashable, Sendable {
    /// Whether the new checkout shows, and why.
    public enum NewCheckout: Hashable, Sendable {
        /// The new checkout flag is on.
        case on
        /// The new checkout flag is off.
        case off
        /// The payments breaker is tripped, so the new checkout is off whatever its flag says.
        case shutOff
    }

    /// Before the flags' first values arrive.
    case loading
    /// The new checkout's state and the checkout layout the experiment assigns.
    case ready(newCheckout: NewCheckout, checkoutLayout: CheckoutLayout)
    /// The flags stopped updating: a vendor's or a store's changes failed.
    case failed

    /// The state `client` gives the screen now.
    ///
    /// - Parameter client: The client to read the new checkout flag and the checkout layout
    ///   experiment from.
    init(_ client: FlagClient) {
        self = .ready(
            newCheckout: NewCheckout(client.evaluation(of: .newCheckout)),
            checkoutLayout: client.variant(of: .checkoutLayout)
        )
    }
}

extension ExampleViewState.NewCheckout {
    /// The new checkout's state from its flag's evaluation: shut off when a breaker gave the flag
    /// its value, else on or off as the flag is.
    fileprivate init(_ evaluation: FlagEvaluation<Bool>) {
        switch (evaluation.reason, evaluation.value) {
        case (.circuitBreaker, _): self = .shutOff
        case (_, true): self = .on
        case (_, false): self = .off
        }
    }
}
