import Mockable

/// A source of flag values: a feature flag service, a file, or a dictionary.
///
/// A vendor answers for the keys it knows and returns `nil` for the rest, and a ``FlagClient``
/// gives those flags their default values. Resolving is synchronous: a vendor evaluates from
/// values it has already fetched.
@Mockable
public protocol Vendor: Sendable {
    /// The value of the flag `key` for `context`, or `nil` when the vendor has none.
    ///
    /// - Parameters:
    ///   - key: The flag's key.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: The vendor's answer, or `nil` for a key it doesn't know.
    /// - Throws: ``VendorError`` when the vendor can't answer.
    func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue?
}
