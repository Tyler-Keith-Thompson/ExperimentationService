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
