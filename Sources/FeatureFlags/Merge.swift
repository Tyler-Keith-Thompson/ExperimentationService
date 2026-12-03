import Afluent

// Written here rather than taken from a package, as neither fits:
// - swift-async-algorithms' `merge` keeps its pending demand in a DequeModule `Deque`, and since
//   swift-collections 1.7.6 the first Deque traps on WASI (DequeModule's `_emptyDequeStorage` is
//   made immortal through `_swift_stdlib_immortalize`, which Swift 6.4.3's WebAssembly runtime
//   defines with another signature). It also takes at most three sequences.
// - Afluent's `flatMap(maxSubscriptions: .unlimited)` merges inner sequences the same way, but its
//   task is never cancelled when the consumer stops, so every stream a listener gave up on would
//   keep its subscriptions to the vendors and stores for good.
// Switch to either once it is fixed: swift-collections' Deque on WASI, or Afluent's flatMap
// cancelling its task when its stream ends.
//
// Each base is read in a child task as fast as it produces, into the stream's unbounded buffer,
// rather than on demand. The in-house bases are subjects' subscriptions, which buffer without
// bound already. A vendor's own `changes` is read eagerly too, so a consumer that stops pulling
// buffers that vendor's keys without bound: chosen over a bounded buffer, because dropping a key
// change would miss a re-resolve.

/// The elements of several sequences, interleaved in the order they arrive, each base's in its own
/// order.
///
/// It ends once every base has ended, and throws the first error a base throws, cancelling the
/// rest. Cancelling the iterating task, or dropping the iterator, ends it and cancels the reading
/// of every base.
struct Merge<Element: Sendable>: AsyncSequence, Sendable {
    /// The sequences whose elements are interleaved.
    let bases: [AnyAsyncSequence<Element>]

    /// A merge of `bases`.
    ///
    /// - Parameter bases: The sequences whose elements are interleaved. With none, the merge ends
    ///   at once.
    init(_ bases: [AnyAsyncSequence<Element>]) {
        self.bases = bases
    }

    func makeAsyncIterator() -> AsyncThrowingStream<Element, any Error>.Iterator {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Element.self)
        // The reading waits for the termination handler, so the handler is in place before the
        // stream can end.
        let handlerSet = SingleValueSubject<Void>()
        let reading = Task { [bases] in
            try? await handlerSet.execute()
            await withTaskGroup(of: Void.self) { group in
                for base in bases {
                    group.addTask {
                        do {
                            for try await element in base {
                                continuation.yield(element)
                            }
                        } catch {
                            // Finishing runs the termination handler, which cancels the reading of
                            // every other base. The stream ends here rather than once the group is
                            // done, as a base that ignores cancellation (a vendor's `changes`) may
                            // never end.
                            continuation.finish(throwing: error)
                        }
                    }
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in reading.cancel() }
        try? handlerSet.send()
        return stream.makeAsyncIterator()
    }
}
