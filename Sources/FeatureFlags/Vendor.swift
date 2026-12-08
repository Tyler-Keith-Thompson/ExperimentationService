// `changes` is an Afluent `AnyAsyncSequence`, so the type alone is re-exported: a vendor written
// against this module names it without importing Afluent, and Afluent's other types stay out of
// every importer's namespace.
@_exported import typealias Afluent.AnyAsyncSequence
import Afluent
import AsyncAlgorithms
import Mockable

/// A source of flag values: a feature flag service, a file, or a dictionary.
///
/// A vendor answers for the keys it knows and returns `nil` for the rest, and a ``FlagClient``
/// asks its next vendor for those flags, or gives them their default values. Resolving is synchronous: a vendor evaluates from
/// values it has already fetched. A vendor whose values change says which keys changed through
/// ``changes``, and a ``FlagClient`` resolves those keys again.
@Mockable
public protocol Vendor: Sendable {
    /// The keys of flags whose values may have changed, each as it changes.
    ///
    /// Each key arrives after its new value is in place. A vendor that replaces its values reports
    /// only the keys whose values changed, each once. A single-key update, such as
    /// ``StaticVendor/updateValue(_:forKey:)``, may report its key even when the value is the same.
    /// Listeners resolve each key again and compare, so an extra key costs them a second resolve,
    /// not a wrong answer. An iterator hears the changes made from its creation on, and keeps each
    /// until it is read: a client may make it well before it starts reading. The sequence ends when
    /// the vendor's values stop changing. A vendor whose values never change needn't implement
    /// it: the default is a sequence that ends at once.
    var changes: AnyAsyncSequence<String> { get }

    /// The name a ``FlagEvaluation`` gives as the source of a value this vendor answered with,
    /// in ``FlagEvaluation/Reason/resolved(by:)``.
    ///
    /// A vendor that doesn't implement it is named after its type.
    var name: String { get }

    /// The value of the flag `key` for `context`, or `nil` when the vendor has none.
    ///
    /// - Parameters:
    ///   - key: The flag's key.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: The vendor's answer, or `nil` for a key it doesn't know.
    /// - Throws: ``VendorError/notReady`` before the vendor has any values, such as before its
    ///   first fetch finishes, or ``VendorError/failed`` when its service is unreachable or
    ///   answered with something it can't read.
    func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue?

    /// Gets the vendor ready to answer for `context`, such as by fetching that context's values,
    /// and returns once it can answer or has failed to.
    ///
    /// A server that evaluates for a different context on each request awaits it, through
    /// ``FlagClient/prepare(for:)``, before it evaluates, so a vendor that fetches per context
    /// answers rather than throwing ``VendorError/notReady``. It never throws: a vendor that can't
    /// get ready throws from ``resolve(_:in:)`` as before, and a ``FlagClient`` gives the flag the
    /// next answer or its default. A vendor that answers for any context from what it already
    /// holds needn't implement it: the default returns at once.
    ///
    /// Cancelling the task that awaits it returns at once. A fetch it started carries on in the
    /// background, and its values are kept, so a caller can bound the wait with a timeout without
    /// costing other callers theirs.
    ///
    /// - Parameter context: Who and what flags are about to be evaluated for.
    func prepare(for context: EvaluationContext) async
}

extension Vendor {
    /// No changes: a sequence that ends at once, for a vendor whose values never change.
    public var changes: AnyAsyncSequence<String> {
        [String]().async.eraseToAnyAsyncSequence()
    }

    /// Returns at once, for a vendor that answers for any context from what it already holds.
    public func prepare(for context: EvaluationContext) async {}

    /// The name of the conforming type, such as `"StaticVendor"`.
    public var name: String {
        String(describing: Self.self)
    }
}
