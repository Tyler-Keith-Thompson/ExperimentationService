public import Events
public import FeatureFlags
public import Trackers
import Foundation
import Synchronization

/// An ``/FeatureFlags/ExposureReporter`` that tracks each exposure through a Traffluent tracker
/// as a ``FlagExposed`` event, once for each run of equal exposures.
///
/// ```swift
/// let reporter = TrackerExposureReporter(tracker: tracker)
/// let client = FlagClient(vendor: vendor, reporter: reporter)
/// client.value(of: FeatureFlag("new-checkout", default: false))  // tracks one FlagExposed
/// client.value(of: FeatureFlag("new-checkout", default: false))  // tracks nothing
/// ```
///
/// An exposure equal to the last one tracked for the same key and targeting key is skipped: a
/// screen that reads a flag on every render tracks it once, until its value, its reason or its
/// kind changes, or another subject reads it. A `Double` value that is NaN equals itself here.
/// Copies share what was tracked.
///
/// What the reporter has tracked lasts as long as the reporter and its copies, unless it is
/// forgotten:
///
/// - Given the tracker's consent, an exposure tracked while ``FlagExposed``'s category wasn't
///   granted, which the tracker dropped or held, is tracked again by the first equal read after
///   the category is granted.
/// - Made with ``init(consent:tracker:)``, which hands the tracker an enricher to run after its
///   sessions enricher, it forgets every exposure once the tracker's session changes, so each
///   session has its own exposures.
///
/// A server tracks for many people, and through a tracker that lasts as long as the process, so it
/// makes one reporter for each request or each user, with ``init(tracker:consent:)``, rather than
/// one for the process: a reporter that lived as long as the process would skip a later request's
/// reads, and keep one exposure for every subject it ever saw.
public struct TrackerExposureReporter: ExposureReporter {
    /// The tracker each event goes through.
    public let tracker: Tracker
    private let consent: Consent?
    private let tracked: TrackedExposures

    /// A reporter that tracks exposures through `tracker`, and, given `consent`, tracks again what
    /// it tracked before ``FlagExposed``'s category was granted.
    ///
    /// - Parameters:
    ///   - tracker: The tracker each ``FlagExposed`` goes through; the app's, which delivers to
    ///     its destinations.
    ///   - consent: The consent `tracker` gates by, or `nil` when it gates by none.
    public init(tracker: Tracker, consent: Consent? = nil) {
        self.tracker = tracker
        self.consent = consent
        tracked = TrackedExposures()
    }

    /// A reporter that tracks exposures through the tracker `makeTracker` returns, and forgets
    /// what it tracked each time that tracker's session changes.
    ///
    /// `makeTracker` gets an enricher that reads each record's session, and puts it among the
    /// tracker's enrichers after `.sessions()`, which sets the session:
    ///
    /// ```swift
    /// let consent = Consent(savedDecisions)
    /// let reporter = TrackerExposureReporter(consent: consent) { sessionChanges in
    ///     Tracker(consent: consent, enrichers: [.sessions(), sessionChanges])
    /// }
    /// let client = FlagClient(vendor: vendor, reporter: reporter)
    /// // Deliver from reporter.tracker.
    /// ```
    ///
    /// The tracker's worker runs the enricher, so the reporter forgets once the worker reaches the
    /// new session's first event, not as the session's timeout passes: a read equal to one
    /// tracked in the session before, made before the new session's first event is tracked, is
    /// skipped.
    ///
    /// - Parameters:
    ///   - consent: The consent the tracker gates by, or `nil` when it gates by none.
    ///   - makeTracker: Makes the tracker each ``FlagExposed`` goes through, given the enricher
    ///     to run after its sessions enricher.
    public init(consent: Consent? = nil, tracker makeTracker: (_ sessionChanges: Enricher) -> Tracker) {
        let tracked = TrackedExposures()
        tracker = makeTracker(tracked.sessionChanges)
        self.consent = consent
        self.tracked = tracked
    }

    /// Tracks `exposure` as a ``FlagExposed`` event, unless it equals the last exposure tracked
    /// for its key and targeting key, and that one was tracked with ``FlagExposed``'s category
    /// granted or the category still isn't.
    ///
    /// Returns at once: the tracker only queues the event.
    ///
    /// - Parameter exposure: The read to track.
    /// - Complexity: O(1) on average for scalar values, O(*n*) for a list or structure of *n*
    ///   values; the reporter keeps the last exposure of each key and targeting key it has seen.
    public func report(_ exposure: Exposure) {
        // Read before taking the reporter's lock, so it never waits on the consent's lock while
        // holding its own.
        let isGranted = consent.map { $0.status(of: FlagExposed.consentCategory) == .granted } ?? true
        tracked.state.withLock { state in
            let subject = Subject(key: exposure.key, targetingKey: exposure.targetingKey)
            if let last = state.exposures[subject], last.exposure.isSameRead(as: exposure), last.wasGranted || !isGranted {
                return
            }
            state.exposures[subject] = TrackedExposure(exposure: exposure, wasGranted: isGranted)
            // Tracked under the lock, so two reads of one subject at once reach the tracker in
            // the order they were deduplicated in. `track` only queues, so the lock is held
            // briefly.
            tracker.track(FlagExposed(exposure))
        }
    }
}

extension TrackerExposureReporter {
    /// Whom an exposure was of: the flag or experiment and the subject it was read for.
    fileprivate struct Subject: Hashable {
        let key: String
        let targetingKey: String?
    }

    /// An exposure tracked, and whether its category was granted when it was.
    fileprivate struct TrackedExposure {
        let exposure: Exposure
        let wasGranted: Bool
    }

    /// The exposures tracked, and the session they were tracked in.
    fileprivate struct State {
        var exposures: [Subject: TrackedExposure] = [:]
        /// The session of the last record the tracker's worker enriched; `nil` before the first,
        /// or when the tracker has no sessions enricher.
        var session: UUID?
    }

    // A Mutex, not an actor: FlagClient reports from its synchronous reads, which can't await an
    // actor, and a hop through a Task would lose the order of reads. The tracker's worker reaches
    // it from an enricher, which is synchronous too. Switch to an actor only if reporting becomes
    // asynchronous. A class, so copies of the reporter share one table.
    fileprivate final class TrackedExposures: Sendable {
        let state = Mutex(State())

        /// Forgets every exposure once a record of another session than the last one comes.
        ///
        /// An enricher rather than a task reading the tracker's records or its `SessionStarted`
        /// events: the records have one reader, the app's delivery, and an enricher placed after
        /// `.sessions()` is the only other place a session's key is seen.
        var sessionChanges: Enricher {
            Enricher { [self] context in
                guard let session = context[SessionKey.self] else { return }
                state.withLock { state in
                    if let current = state.session, current != session {
                        state.exposures.removeAll()
                    }
                    state.session = session
                }
            }
        }
    }
}

extension Exposure {
    /// Whether `other`, an exposure of the same key and targeting key, is the same read as this
    /// one: the same value, reason and kind, where a NaN is the same as NaN.
    fileprivate func isSameRead(as other: Exposure) -> Bool {
        reason == other.reason && kind == other.kind && value.isSame(as: other.value)
    }
}

extension FlagValue {
    /// Whether `other` is this value, as `==` says, except that a NaN is the same as NaN: a flag
    /// whose value is NaN reads the same each time, and would otherwise be tracked on every read.
    fileprivate func isSame(as other: FlagValue) -> Bool {
        switch (self, other) {
        case let (.double(value), .double(otherValue)):
            value == otherValue || (value.isNaN && otherValue.isNaN)
        case let (.list(values), .list(otherValues)):
            values.count == otherValues.count && zip(values, otherValues).allSatisfy { $0.isSame(as: $1) }
        case let (.structure(values), .structure(otherValues)):
            values.count == otherValues.count
                && values.allSatisfy { key, value in otherValues[key].map(value.isSame(as:)) ?? false }
        default:
            self == other
        }
    }
}
