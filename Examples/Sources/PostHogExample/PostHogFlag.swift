#if canImport(PostHog)
import FeatureFlags
import Foundation
import PostHog

/// A flag as the SDK holds it: its value and payload.
struct PostHogFlag: Hashable, Sendable {
    /// A multivariate flag's variant as text, any other flag as whether it is enabled.
    let value: FlagValue
    /// The flag's JSON payload, or `nil` when it has none.
    let payload: FlagValue?

    /// Every flag `sdk` holds, by key; empty when it holds none.
    static func all(in sdk: PostHogSDK) -> [String: PostHogFlag] {
        let flags = (sdk.getAllFeatureFlags() ?? []).map { result in
            (result.key, PostHogFlag(value: result.flagValue, payload: result.payloadValue))
        }
        // The SDK keys its flags by key, so no two share one; the last would win if they did.
        return Dictionary(flags) { _, last in last }
    }
}

extension PostHogFeatureFlagResult {
    /// The flag's value: a multivariate flag's variant as text, any other flag as whether it is
    /// enabled.
    var flagValue: FlagValue {
        variant.map(FlagValue.string) ?? .bool(enabled)
    }

    /// The flag's payload, or `nil` when it has none, or one JSON can't write.
    var payloadValue: FlagValue? {
        payload.flatMap(FlagValue.init(jsonObject:))
    }
}

extension FlagValue {
    /// The value a JSON object (as JSONSerialization reads one) holds, or `nil` for JSON's null or
    /// anything JSON can't write.
    fileprivate init?(jsonObject: Any) {
        // Through JSON, so FlagValue's decoding decides each shape, Booleans (which Foundation
        // stores as numbers) included.
        guard let data = try? JSONSerialization.data(withJSONObject: jsonObject, options: .fragmentsAllowed),
              let value = try? JSONDecoder().decode(FlagValue.self, from: data),
              value != .null
        else {
            return nil
        }
        self = value
    }
}
#endif
