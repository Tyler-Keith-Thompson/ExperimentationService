import Foundation

/// A type a flag can hold: one made from the ``FlagValue`` a vendor answers with.
///
/// `Bool`, `String`, `Int` and `Double` conform. A `Decodable` type conforms by declaring it,
/// and is decoded from the value as from the JSON it reads as:
///
/// ```swift
/// enum Theme: String, Codable, FlagValueConvertible { case light, dark }
/// ```
public protocol FlagValueConvertible: Sendable {
    /// The value `flagValue` holds.
    ///
    /// - Parameter flagValue: A vendor's answer.
    /// - Throws: ``TypeMismatch`` when `flagValue` isn't of a shape this type holds.
    init(flagValue: FlagValue) throws(TypeMismatch)
}

extension FlagValueConvertible where Self: Decodable {
    /// The value decoded from `flagValue` as from the JSON it reads as.
    ///
    /// - Parameter flagValue: A vendor's answer.
    /// - Throws: ``TypeMismatch`` when decoding fails.
    /// - Complexity: O(*n*), where *n* is the size of `flagValue`'s JSON.
    public init(flagValue: FlagValue) throws(TypeMismatch) {
        // A round trip through JSON reuses Foundation's decoder on every platform, rather than a
        // Decoder over FlagValue written here: a vendor's answer is small. Write that Decoder if a
        // benchmark shows the round trip matters.
        do {
            let json = try JSONEncoder().encode(flagValue)
            self = try JSONDecoder().decode(Self.self, from: json)
        } catch {
            throw TypeMismatch()
        }
    }
}

extension Bool: FlagValueConvertible {
    /// The Boolean `flagValue` holds.
    ///
    /// - Throws: ``TypeMismatch`` unless `flagValue` is ``FlagValue/bool(_:)``.
    public init(flagValue: FlagValue) throws(TypeMismatch) {
        guard case .bool(let value) = flagValue else { throw TypeMismatch() }
        self = value
    }
}

extension String: FlagValueConvertible {
    /// The text `flagValue` holds.
    ///
    /// - Throws: ``TypeMismatch`` unless `flagValue` is ``FlagValue/string(_:)``.
    public init(flagValue: FlagValue) throws(TypeMismatch) {
        guard case .string(let value) = flagValue else { throw TypeMismatch() }
        self = value
    }
}

extension Int: FlagValueConvertible {
    /// The whole number `flagValue` holds.
    ///
    /// - Throws: ``TypeMismatch`` unless `flagValue` is ``FlagValue/int(_:)``.
    public init(flagValue: FlagValue) throws(TypeMismatch) {
        guard case .int(let value) = flagValue else { throw TypeMismatch() }
        self = value
    }
}

extension Double: FlagValueConvertible {
    /// The number `flagValue` holds, whole numbers included, as JSON writes `1.0` as `1`.
    ///
    /// - Throws: ``TypeMismatch`` unless `flagValue` is ``FlagValue/double(_:)`` or
    ///   ``FlagValue/int(_:)``.
    public init(flagValue: FlagValue) throws(TypeMismatch) {
        switch flagValue {
        case .double(let value): self = value
        case .int(let value): self = Double(value)
        default: throw TypeMismatch()
        }
    }
}
