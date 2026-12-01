#if canImport(Split)
import Afluent
import Clocks

// A vendor keeps this behind a Mutex: its loads begin and end on whichever task runs them, and
// `run()` reads it between sleeps. Waiting for loads to settle is a SingleValueSubject rather than
// a PassthroughSubject, as cancelling `run()` while it waits must end only that wait (AFLU-58), and
// a SingleValueSubject resumes its waiters after releasing its own lock, so it can't deadlock with
// that cancellation (AFLU-90).
//
// The same schedule as ConfigCatExample's and StatsigExample's, written again: each example adapter
// is copied into an app on its own, so none imports another.

/// When a vendor's loads ran, which decides when ``SplitVendor/run()`` refreshes next.
struct RefreshSchedule {
    /// What ``SplitVendor/run()`` waits for before it next considers refreshing.
    enum Wait {
        /// The instant the values are the refresh interval old.
        case deadline(AnyClock<Duration>.Instant)
        /// The end of the loads running, or of the first load, when none has ended yet.
        case settled(SingleValueSubject<Void>)
    }

    private var running = 0
    private var latestEnd: AnyClock<Duration>.Instant?
    // Sent once no load runs and one has ended; replaced by an unsent one when the next load
    // begins.
    private var settled = SingleValueSubject<Void>()

    /// What to wait for: the deadline `interval` after the latest load ended, or, while a load runs
    /// or before any has ended, the loads settling.
    func wait(interval: Duration) -> Wait {
        guard running == 0, let latestEnd else {
            return .settled(settled)
        }
        return .deadline(latestEnd.advanced(by: interval))
    }

    /// Records that a load began.
    mutating func begin() {
        if running == 0, latestEnd != nil {
            settled = SingleValueSubject()
        }
        running += 1
    }

    /// Records that a load began, when the values are `interval` old at `now` and no load runs.
    ///
    /// - Returns: Whether a load began, which the caller then runs.
    mutating func beginIfDue(at now: AnyClock<Duration>.Instant, interval: Duration) -> Bool {
        guard running == 0, let latestEnd, latestEnd.advanced(by: interval) <= now else {
            return false
        }
        begin()
        return true
    }

    /// Records that a load ended at `now`.
    ///
    /// - Returns: The subject to send once the caller releases the lock, when no load runs any
    ///   more.
    mutating func end(at now: AnyClock<Duration>.Instant) -> SingleValueSubject<Void>? {
        running -= 1
        latestEnd = now
        return running == 0 ? settled : nil
    }
}
#endif
