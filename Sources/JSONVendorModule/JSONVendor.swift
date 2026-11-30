import Afluent
import FeatureFlags
import Foundation
import Synchronization

// A class rather than a struct over shared storage: a struct's copies would share their reloads,
// which no reader of a value type expects. The values sit behind a Mutex because `resolve` is
// synchronous, so an actor's hops would make it async; switch to an actor if a reload ever has
// to await. The keys go out through a PassthroughSubject, which fans each one out to every
// listener subscribed at the time.
//
// The vendor takes bytes rather than a URL: reading a bundled file or downloading one is a
// transport's job, which the app owns, so this module knows nothing of disks or networks.

/// A vendor that answers from a JSON document of flag values, whatever the context: a file the
/// app bundles, or bytes it downloads.
///
/// The document is an object whose keys are flags' keys and whose values are their values, in
/// any JSON shape:
///
/// ```json
/// {"new-checkout": true, "limit": 3, "theme": "dark", "banner": {"title": "Sale"}}
/// ```
///
/// Reading the bytes is the app's job:
///
/// ```swift
/// if let url = Bundle.main.url(forResource: "flags", withExtension: "json") {
///     let vendor = try JSONVendor(Data(contentsOf: url))
///     let client = FlagClient(vendor: vendor)
/// }
/// ```
///
/// Calling ``reload(_:)`` with a new document, such as one downloaded later, replaces the values
/// and reports the keys whose values changed through ``changes``. Every holder of the vendor sees
/// the new values, so it is a class.
public final class JSONVendor: Vendor {
    private let storage: Mutex<[String: FlagValue]>
    private let changedKeys = PassthroughSubject<String>()

    /// The value of each flag the document holds, by key.
    ///
    /// - Complexity: O(1); the dictionary is copied on write.
    public var values: [String: FlagValue] {
        storage.withLock { $0 }
    }

    /// The name evaluations give as the source of the vendor's answers.
    public let name: String

    /// The key of each flag whose value a reload adds, changes or removes, from when an iterator
    /// is made.
    public var changes: AnyAsyncSequence<String> {
        changedKeys.eraseToAnyAsyncSequence()
    }

    /// A vendor answering with the values in `document`.
    ///
    /// - Parameters:
    ///   - document: A JSON object of flag values, by key.
    ///   - name: The name evaluations give as the source of the vendor's answers, so that two
    ///     JSON vendors of one client can be told apart.
    /// - Throws: ``MalformedDocument`` when `document` isn't JSON or its top level isn't an object.
    /// - Complexity: O(*n*), where *n* is the size of `document`.
    public init(_ document: Data, name: String = "JSONVendor") throws(MalformedDocument) {
        storage = Mutex(try Self.values(in: document))
        self.name = name
    }

    /// The value for `key` in the document, or `nil` when it has none.
    ///
    /// - Complexity: O(1) on average.
    public func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        storage.withLock { $0[key] }
    }

    /// Answers with the values in `document` from now on, and reports through ``changes`` each
    /// key whose value it adds, changes or removes, in sorted order.
    ///
    /// A document no different from the current one reports nothing.
    ///
    /// - Parameter document: A JSON object of flag values, by key.
    /// - Throws: ``MalformedDocument`` when `document` isn't JSON or its top level isn't an
    ///   object; the vendor then keeps its values and reports nothing.
    /// - Complexity: O(*n* + *k* log *k*), where *n* is the size of `document` and *k* the number
    ///   of keys in either document, plus one step per listener to ``changes`` for each changed key.
    public func reload(_ document: Data) throws(MalformedDocument) {
        let newValues = try Self.values(in: document)
        let changed = storage.withLock { values in
            let changed = values.keysDiffering(from: newValues)
            values = newValues
            return changed
        }
        for key in changed {
            changedKeys.send(key)
        }
    }

    private static func values(in document: Data) throws(MalformedDocument) -> [String: FlagValue] {
        do {
            return try JSONDecoder().decode([String: FlagValue].self, from: document)
        } catch {
            throw MalformedDocument()
        }
    }
}

extension [String: FlagValue] {
    /// The keys whose value differs between `self` and `other`, present in one and not the other
    /// included, sorted.
    fileprivate func keysDiffering(from other: Self) -> [String] {
        let differing = Set(keys).union(other.keys).filter { self[$0] != other[$0] }
        return differing.sorted()
    }
}
