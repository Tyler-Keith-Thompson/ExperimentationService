import Afluent
import AsyncAlgorithms
import FeatureFlags

extension FlagClient {
    /// The example screen's state now, then its state again each time the new checkout flag, the
    /// payments breaker or the checkout layout experiment changes: through a vendor, an override
    /// (the drawer's Feature Flags plugin sets those), a lock, or the breaker being tripped or
    /// reset.
    ///
    /// A state equal to the one before it isn't repeated. Nothing is read until the first element
    /// is requested.
    ///
    /// - Returns: The states, ending with ``ExampleViewState/failed`` when a vendor's or a store's
    ///   changes fail, and without it when every stream of changes finishes. Cancelling the
    ///   iterating task ends the sequence, or throws `CancellationError` from it.
    public func exampleViewStates() -> AnyAsyncSequence<ExampleViewState> {
        // Each change reads the whole state from the client again, rather than combining the
        // latest value of each stream: tripping the breaker changes both the flag and the
        // breaker, and the screen shows that as one state, never the flag's change alone.
        return merge(
            values(of: .newCheckout).map { _ in },
            states(of: .payments).map { _ in },
            variants(of: .checkoutLayout).map { _ in }
        )
        .map { ExampleViewState(self) }
        .removeDuplicates()
        .replaceError(with: .failed)
        .eraseToAnyAsyncSequence()
    }
}

