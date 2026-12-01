import Clocks
import FeatureFlags
import Foundation
import RESTService

/// An ``OFREPVendor``'s state between refreshes: the context it evaluates for, the evaluations of
/// its last successful refresh, and how the latest one went.
struct EvaluationCache {
    /// The context requests evaluate for.
    private(set) var context: EvaluationContext
    private(set) var state = State.notLoaded
    /// The earliest a polling vendor sends again, as the server's `Retry-After` asked, or `nil`.
    private(set) var notBefore: AnyClock<Duration>.Instant?
    /// The number of the newest request begun.
    private var newestRequest: UInt64 = 0
    /// Responses to requests numbered up to this one are dropped: one answered after a newer
    /// response, or a request for a context since replaced.
    private var appliedThrough: UInt64 = 0

    init(context: EvaluationContext) {
        self.context = context
    }

    /// The cache's values and how the latest refresh went: one case per combination that can be
    /// true, so the values served and the status reported never disagree.
    enum State {
        case notLoaded
        case failed(OFREPVendor.Failure)
        case ready(Snapshot)
        case stale(Snapshot, OFREPVendor.Failure)

        var snapshot: Snapshot? {
            switch self {
            case .notLoaded, .failed: nil
            case .ready(let snapshot), .stale(let snapshot, _): snapshot
            }
        }

        var status: OFREPVendor.Status {
            switch self {
            case .notLoaded: .notLoaded
            case .failed(let failure): .failed(failure)
            case .ready: .ready
            case .stale(_, let failure): .stale(failure)
            }
        }
    }

    /// The evaluations of a successful refresh, and the entity tag the server gave them.
    struct Snapshot {
        var evaluations: [String: Evaluation]
        var eTag: EntityTag?
    }

    /// The value the last successful refresh gave `key`, or `nil` when the server doesn't know
    /// the flag.
    ///
    /// - Throws: `VendorError.notReady` before any refresh has finished, and `VendorError.failed`
    ///   when refreshes have failed with none succeeding, or the server answered the flag with an
    ///   error.
    func value(of key: String) throws(VendorError) -> FlagValue? {
        let snapshot: Snapshot
        switch state {
        case .notLoaded: throw .notReady
        case .failed: throw .failed
        case .ready(let fetched), .stale(let fetched, _): snapshot = fetched
        }
        switch snapshot.evaluations[key] {
        case .value(let value): return value
        case .failed: throw .failed
        case nil: return nil
        }
    }

    /// Numbers a new request, first switching to `newContext` when it differs from the current
    /// one, which drops the responses still due for the old context and its entity tag.
    mutating func begin(changingContextTo newContext: EvaluationContext?, at instant: AnyClock<Duration>.Instant) -> Attempt {
        if let newContext, newContext != context {
            context = newContext
            appliedThrough = newestRequest
            if case .ready(var snapshot) = state {
                snapshot.eTag = nil
                state = .ready(snapshot)
            } else if case .stale(var snapshot, let failure) = state {
                snapshot.eTag = nil
                state = .stale(snapshot, failure)
            }
        }
        newestRequest += 1
        return Attempt(number: newestRequest, context: context, eTag: state.snapshot?.eTag, sentAt: instant)
    }

    /// Takes `outcome` as the answer to `attempt`, unless a newer answer or a context change has
    /// made it stale, and gives the keys whose values it changed, sorted.
    ///
    /// - Throws: The outcome's failure, whether or not it was taken.
    mutating func record(_ outcome: Outcome, of attempt: Attempt) throws(OFREPVendor.Failure) -> [String] {
        guard attempt.number > appliedThrough else {
            if case .failed(let failure, _) = outcome {
                throw failure
            }
            return []
        }
        appliedThrough = attempt.number
        switch outcome {
        case .evaluated(let evaluations, let eTag):
            let previous = state.snapshot?.evaluations ?? [:]
            state = .ready(Snapshot(evaluations: evaluations, eTag: eTag))
            notBefore = nil
            return previous.keysDiffering(from: evaluations)
        case .notModified:
            // A server that answers 304 to a request that named no entity tag has sent nothing
            // to keep.
            guard let snapshot = state.snapshot, attempt.eTag != nil else {
                return try fail(.unexpectedStatus, retryAfter: nil, of: attempt)
            }
            state = .ready(snapshot)
            notBefore = nil
            return []
        case .failed(let failure, let retryAfter):
            return try fail(failure, retryAfter: retryAfter, of: attempt)
        }
    }

    private mutating func fail(
        _ failure: OFREPVendor.Failure,
        retryAfter: Duration?,
        of attempt: Attempt
    ) throws(OFREPVendor.Failure) -> [String] {
        state = state.snapshot.map { .stale($0, failure) } ?? .failed(failure)
        notBefore = retryAfter.map { attempt.sentAt.advanced(by: $0) }
        throw failure
    }
}

extension [String: Evaluation] {
    // The same diff as JSONVendor's, written again rather than shared: a module both vendors
    // import for four lines would couple them for less than it saves.
    /// The keys whose evaluation differs between `self` and `other`, present in one and not the
    /// other included, sorted.
    fileprivate func keysDiffering(from other: Self) -> [String] {
        let differing = Set(keys).union(other.keys).filter { self[$0] != other[$0] }
        return differing.sorted()
    }
}
