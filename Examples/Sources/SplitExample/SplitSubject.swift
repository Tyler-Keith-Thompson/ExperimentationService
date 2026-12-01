#if canImport(Split)
import FeatureFlags
import Foundation
import Split

// A value rather than the SDK's Key, a class it doesn't mark Sendable, so a load can carry it
// across tasks and compare it with the subject of the client it holds.

/// Who a Split client evaluates for: a matching key, a bucketing key, and the attributes Split's
/// matchers read.
struct SplitSubject: Hashable, Sendable {
    /// The key Split targets by, which whitelists and segments match.
    let matchingKey: String
    /// The key Split buckets by in percentage rollouts, or `nil` to bucket by ``matchingKey``.
    let bucketingKey: String?
    /// The attributes Split's attribute matchers read.
    let attributes: [String: FlagValue]

    /// The subject `context` describes.
    ///
    /// The targeting key is the matching key, and a text `bucketingKey` attribute the bucketing key.
    /// Every other attribute is an attribute, as ``splitAttributes`` maps it.
    ///
    /// - Throws: ``SplitVendor/Failure/invalidContext`` when the targeting key is missing, blank or
    ///   longer than 250 characters, or the `bucketingKey` attribute isn't text of that kind.
    init(validating context: EvaluationContext) throws(SplitVendor.Failure) {
        guard let matchingKey = context.targetingKey, matchingKey.isSplitKey else {
            throw .invalidContext
        }
        var attributes = context.attributes
        let bucketingKey: String?
        switch attributes.removeValue(forKey: "bucketingKey") {
        case nil:
            bucketingKey = nil
        case .string(let key) where key.isSplitKey:
            bucketingKey = key
        default:
            throw .invalidContext
        }
        self.matchingKey = matchingKey
        self.bucketingKey = bucketingKey
        self.attributes = attributes
    }

    /// The SDK's key for the subject.
    var key: Key {
        Key(matchingKey: matchingKey, bucketingKey: bucketingKey)
    }

    /// The attributes as the SDK reads them: text, whole numbers, decimals and Booleans as they
    /// are, a list of text as a list, and any other list or structure as its JSON text; a null is
    /// left out.
    ///
    /// Split's text matchers read text, its number and date matchers numbers (a date as
    /// milliseconds since 1970), its Boolean matcher a Boolean, and its set matchers lists of
    /// text; the SDK drops any attribute of another type.
    var splitAttributes: [String: Any] {
        attributes.compactMapValues(\.splitAttribute)
    }
}

extension String {
    /// Whether the text is a key Split's SDK takes: not blank, and at most 250 characters, its
    /// `ValidationConfig.maximumKeyLength` in 3.8.2.
    fileprivate var isSplitKey: Bool {
        !trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && count <= 250
    }
}

extension FlagValue {
    /// The value as a Split attribute, or `nil` for one the subject leaves out.
    fileprivate var splitAttribute: Any? {
        switch self {
        case .bool(let value):
            return value
        case .string(let value):
            return value
        case .int(let value):
            return value
        case .double(let value):
            return value
        case .list(let values):
            let texts = values.compactMap { value -> String? in
                guard case .string(let text) = value else { return nil }
                return text
            }
            return texts.count == values.count ? texts : jsonText
        case .structure:
            return jsonText
        case .null:
            return nil
        }
    }

    /// The value as JSON text, or `nil` when JSON can't write it.
    private var jsonText: String? {
        // Sorted keys, so one structure gives one text, which a matcher can compare.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }
}
#endif
