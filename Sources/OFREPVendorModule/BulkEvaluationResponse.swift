import FeatureFlags
import Foundation

/// The body of a successful OFREP bulk evaluation: `{"flags": [entry, …]}`, each entry a flag's
/// key with either its `value` or an `errorCode`.
///
/// Each entry's `reason`, `variant` and `metadata`, and the response's own `metadata`, are read
/// past: a vendor answers with values alone.
struct BulkEvaluationResponse: Decodable {
    /// The answer for each flag the server evaluated, by key, leaving out those it doesn't know
    /// (`FLAG_NOT_FOUND`). When the server lists a key twice, the last entry wins.
    var evaluations: [String: Evaluation]

    private enum CodingKeys: String, CodingKey {
        case flags
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try container.decode([Entry].self, forKey: .flags)
        evaluations = Dictionary(
            entries.compactMap { entry in entry.evaluation.map { (entry.key, $0) } },
            uniquingKeysWith: { _, last in last }
        )
    }

    /// `body` decoded.
    ///
    /// - Throws: ``OFREPVendor/Failure/malformedResponse`` when `body` isn't such a JSON object.
    static func decoded(from body: Data) throws(OFREPVendor.Failure) -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: body)
        } catch {
            throw .malformedResponse
        }
    }
}

/// One element of a bulk response's `flags`.
private struct Entry: Decodable {
    var key: String
    /// The answer, or `nil` for a flag the server doesn't know.
    var evaluation: Evaluation?

    private enum CodingKeys: String, CodingKey {
        case key, value, errorCode
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        // An error code decides it before a value does, as a server may send a placeholder value
        // beside one. `contains` rather than `decodeIfPresent` for the value, which would read a
        // JSON null as no value at all.
        if let errorCode = try container.decodeIfPresent(String.self, forKey: .errorCode), !errorCode.isEmpty {
            evaluation = errorCode == "FLAG_NOT_FOUND" ? nil : .failed
        } else if container.contains(.value) {
            evaluation = .value(try container.decode(FlagValue.self, forKey: .value))
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .value,
                in: container,
                debugDescription: "An entry holds neither a value nor an error code."
            )
        }
    }
}
