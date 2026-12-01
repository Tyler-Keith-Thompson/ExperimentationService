#if canImport(Statsig)
import FeatureFlags
import Foundation
import Statsig

extension StatsigUser {
    /// The user `context` describes.
    ///
    /// The targeting key is the user ID. The text attributes `email`, `ip`, `country`, `locale`,
    /// `appVersion` and `userAgent` fill the user's fields of those names, and `customIDs`, a
    /// structure, its custom IDs from the members that are text. Every other attribute is a custom
    /// field: a Boolean or text as it is, a number as a `Double`, a list of text as a list, and any
    /// other list or structure as its JSON text. A null, or a number JSON can't write, is left out.
    init(_ context: EvaluationContext) {
        // Each well-known attribute leaves `custom` as it fills its field, so `custom` is made last.
        var custom = context.attributes
        let customIDs = custom["customIDs"]?.textMembers
        if customIDs != nil {
            custom.removeValue(forKey: "customIDs")
        }
        let email = custom.removeText(forKey: "email")
        let ip = custom.removeText(forKey: "ip")
        let country = custom.removeText(forKey: "country")
        let locale = custom.removeText(forKey: "locale")
        let appVersion = custom.removeText(forKey: "appVersion")
        let userAgent = custom.removeText(forKey: "userAgent")
        self.init(
            userID: context.targetingKey,
            email: email,
            ip: ip,
            country: country,
            locale: locale,
            appVersion: appVersion,
            custom: custom.compactMapValues(\.customValue),
            customIDs: customIDs,
            userAgent: userAgent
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
    /// A structure's members that are text, or `nil` for anything but a structure.
    fileprivate var textMembers: [String: String]? {
        guard case .structure(let members) = self else {
            return nil
        }
        return members.compactMapValues { member in
            guard case .string(let text) = member else {
                return nil
            }
            return text
        }
    }

    /// The value as a Statsig custom field, or `nil` for one the user leaves out.
    fileprivate var customValue: (any StatsigUserCustomTypeConvertible)? {
        switch self {
        case .bool(let value):
            return value
        case .string(let value):
            return value
        case .int(let value):
            return Double(value)
        // The SDK drops every custom field when one isn't valid JSON, as NaN and infinity aren't.
        case .double(let value):
            return value.isFinite ? value : nil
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
