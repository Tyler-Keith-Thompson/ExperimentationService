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
        let client = self
        // Each change reads the whole state from the client again, rather than combining the
        // latest value of each stream: tripping the breaker changes both the flag and the
        // breaker, and the screen shows that as one state, never the flag's change alone.
        return Deferred {
            merge(
                AsyncThrowingStream(changesOf: { client.values(of: .newCheckout) }),
                AsyncThrowingStream(changesOf: { client.states(of: .payments) }),
                AsyncThrowingStream(changesOf: { client.variants(of: .checkoutLayout) })
            )
        }
        .map { ExampleViewState(client) }
        .removeDuplicates()
        .replaceError(with: .failed)
        .eraseToAnyAsyncSequence()
    }
}

extension AsyncThrowingStream where Element == Void, Failure == any Error {
    // FlagClient's streams are opaque sequences that don't promise Sendable, which `merge` needs
    // of its bases, so each is iterated in a task of its own and each element passed on through
    // this stream. The task makes the sequence itself, from the Sendable client, so nothing
    // crosses isolation, and it is cancelled when the stream's iterator is dropped. Iterate
    // FlagClient's streams directly once they are declared Sendable (ES2-39).
    // It buffers only the newest tick: each one means "read the client again", so ticks that
    // arrive before the reader asks fold into one.
    fileprivate init(changesOf makeBase: @escaping @Sendable () -> any AsyncSequence) {
        self.init(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                do {
                    try await Self.forEach(in: makeBase()) { continuation.yield() }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // Generic, so the existential `base` is opened here and the task's closure above captures no
    // generic metatype, which isn't Sendable.
    private static func forEach(in base: some AsyncSequence, _ body: () -> Void) async throws {
        for try await _ in base {
            body()
        }
    }
}
