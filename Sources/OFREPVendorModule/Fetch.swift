import Afluent

// A SingleValueSubject per fetch rather than a shared unit of work (`shareFromCache`): whether a
// fetch starts or joins one in flight is decided under the vendor's Mutex, which an AUOWCache's own
// lock can't take part in, and a waiter's cancellation must end only its own wait. Iterating the
// subject through `toAsyncSequence()` does that, where `execute()` would cancel the subject for
// every waiter.
/// One fetch of a context's evaluations: the request it sends, and the signal that it has ended.
struct Fetch: Sendable {
    var attempt: Attempt
    /// Sent once the fetch's outcome is recorded, or it ended without one.
    let done = SingleValueSubject<Void>()

    /// Returns once the fetch has ended, or at once when the waiting task is cancelled, leaving the
    /// fetch running for everyone else.
    func waitUntilDone() async {
        var waiting = done.toAsyncSequence().makeAsyncIterator()
        _ = try? await waiting.next()
    }
}
