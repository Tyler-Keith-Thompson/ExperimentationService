import FeatureFlags
import Foundation

/// The body of an OFREP bulk evaluation request: `{"context": {"targetingKey": …, attributes…}}`.
struct BulkEvaluationRequest: Encodable {
    var context: EvaluationContext

    private enum CodingKeys: String, CodingKey {
        case context
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(context.ofrepFields, forKey: .context)
    }

    /// The request's JSON, its keys sorted so equal contexts give equal bytes.
    ///
    /// - Throws: ``OFREPVendor/Failure/invalidContext`` when JSON can't hold an attribute, such as
    ///   a `double` that isn't finite.
    func encoded() throws(OFREPVendor.Failure) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        do {
            return try encoder.encode(self)
        } catch {
            throw .invalidContext
        }
    }
}

extension EvaluationContext {
    // OFREP puts the targeting key among the attributes, so it wins over an attribute of the same
    // name, as the key is what the server buckets by.
    fileprivate var ofrepFields: [String: FlagValue] {
        var fields = attributes
        if let targetingKey {
            fields["targetingKey"] = .string(targetingKey)
        }
        return fields
    }
}
