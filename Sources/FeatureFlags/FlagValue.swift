/// A value a vendor answers with for a flag: the shapes every vendor's API can express.
///
/// A ``FlagClient`` converts it to the flag's own type through ``FlagValueConvertible``.
public enum FlagValue: Hashable, Sendable {
    /// A Boolean.
    case bool(Bool)
    /// A whole number.
    case int(Int)
    /// A floating-point number.
    case double(Double)
    /// Text.
    case string(String)
    /// An ordered list of values.
    case list([FlagValue])
    /// Named values, as a JSON object holds them.
    case structure([String: FlagValue])
    /// No value.
    case null
}

extension FlagValue: Encodable {
    /// Encodes the value as the JSON it reads as: a list as an array, a structure as an object.
    ///
    /// - Throws: The encoder's error, such as for a `double` that JSON can't write.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .list(let values): try container.encode(values)
        case .structure(let values): try container.encode(values)
        case .null: try container.encodeNil()
        }
    }
}

extension FlagValue: Decodable {
    /// Decodes the JSON value as the case it reads as: `null` as ``FlagValue/null``, `true` as a
    /// Boolean, a number with no fraction (`3`, `3.0`, `3e2`) that fits an `Int` as a whole number,
    /// any other number as a floating-point one, an array as a list and an object as a structure.
    ///
    /// JSON writes a whole floating-point number as an integer, so `.double(2.0)` comes back as
    /// `.int(2)`; a `Double` flag reads either.
    ///
    /// - Throws: `DecodingError.dataCorrupted` when the value is none of those shapes, as a
    ///   decoder other than JSON's can give; the decoder's error when it can't read a value.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        // The order matters: a Boolean before a number, so a decoder that reads `true` as `1`
        // still gives a Boolean, and a whole number before a floating-point one, which would
        // read `3` too.
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let values = try? container.decode([FlagValue].self) {
            self = .list(values)
        } else if let values = try? container.decode([String: FlagValue].self) {
            self = .structure(values)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Not null, a Boolean, a number, text, an array or an object."
            )
        }
    }
}
