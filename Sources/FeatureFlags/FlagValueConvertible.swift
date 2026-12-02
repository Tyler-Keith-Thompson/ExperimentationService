import Foundation

/// A type a flag can hold: one made from the ``FlagValue`` a vendor answers with, and written
/// back as one.
///
/// `Bool`, `String`, `Int`, `Double` and ``FlagValue`` itself conform. A `Codable` type conforms
/// by declaring it, and is decoded from the value, and encoded to it, as the JSON it reads as:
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

    /// The value as a vendor would answer with it, so ``init(flagValue:)`` reads it back: what an
    /// ``Exposure`` reports.
    ///
    /// - Throws: ``TypeMismatch`` when no ``FlagValue`` holds this value, such as a `Codable` value
    ///   whose JSON can't be written.
    var flagValue: FlagValue { get throws(TypeMismatch) }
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

extension FlagValueConvertible where Self: Encodable {
    /// The value encoded as the JSON it reads as, then read as a ``FlagValue``.
    ///
    /// - Throws: ``TypeMismatch`` when encoding fails, as it does for a value holding a number JSON
    ///   can't write (NaN or an infinity).
    /// - Complexity: O(*n*), where *n* is the size of the value's JSON.
    public var flagValue: FlagValue {
        get throws(TypeMismatch) {
            // The same JSON round trip as init(flagValue:), the other way.
            do {
                let json = try JSONEncoder().encode(self)
                return try JSONDecoder().decode(FlagValue.self, from: json)
            } catch {
                throw TypeMismatch()
            }
        }
    }
}

extension FlagValue: FlagValueConvertible {
    /// `flagValue` itself, so a flag of type ``FlagValue`` takes any vendor answer as it is.
    public init(flagValue: FlagValue) {
        self = flagValue
    }

    /// The value itself.
    public var flagValue: FlagValue {
        self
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

    /// The Boolean as ``FlagValue/bool(_:)``.
    public var flagValue: FlagValue {
        .bool(self)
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

    /// The text as ``FlagValue/string(_:)``.
    public var flagValue: FlagValue {
        .string(self)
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

    /// The whole number as ``FlagValue/int(_:)``.
    public var flagValue: FlagValue {
        .int(self)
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

    /// The number as ``FlagValue/double(_:)``, whatever its value, NaN and the infinities included.
    public var flagValue: FlagValue {
        .double(self)
    }
}
