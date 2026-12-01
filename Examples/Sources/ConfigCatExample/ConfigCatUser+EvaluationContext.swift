#if canImport(ConfigCat)
import ConfigCat
import FeatureFlags
import Foundation

extension ConfigCatUser {
    /// The user `context` describes, or no user for an empty context, which ConfigCat evaluates
    /// with no user at all.
    ///
    /// The targeting key is the user's identifier, which percentage options bucket by; a context
    /// with attributes and no targeting key has the empty identifier. The text attributes `email`
    /// and `country` fill the user's fields of those names. Every other attribute is a custom
    /// attribute: text, a whole number or a decimal as it is, a Boolean as `"true"` or `"false"`, a
    /// list of text as a list, and any other list or structure as its JSON text. A null, or a
    /// number JSON can't write inside a structure, is left out.
    convenience init?(_ context: EvaluationContext) {
        guard context.targetingKey != nil || !context.attributes.isEmpty else {
            return nil
        }
        // Each well-known attribute leaves `custom` as it fills its field, so `custom` is made last.
        var custom = context.attributes
        let email = custom.removeText(forKey: "email")
        let country = custom.removeText(forKey: "country")
        self.init(
            identifier: context.targetingKey ?? "",
            email: email,
            country: country,
            custom: custom.compactMapValues(\.customAttribute)
        )
    }
}

extension [String: FlagValue] {
    /// Removes and returns the attribute `key` when it is text; leaves any other value in place.
    fileprivate mutating func removeText(forKey key: String) -> String? {
        guard case .string(let text) = self[key] else {
            return nil
        }
        removeValue(forKey: key)
        return text
    }
}

extension FlagValue {
    /// The value as a ConfigCat custom attribute, or `nil` for one the user leaves out.
    ///
    /// ConfigCat's text comparators take text, its number and date comparators numbers, and its
    /// array comparators lists of text, each converting what else it can with a logged warning; so
    /// every value goes in as the type the comparator it suits reads without one.
    fileprivate var customAttribute: Any? {
        switch self {
        case .bool(let value):
            return value ? "true" : "false"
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
        // Sorted keys, so one structure gives one text, which targeting rules can match.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }
}
#endif
