#if canImport(ConfigCat)
import ConfigCat
import FeatureFlags

// A key the config lacks is looked up among the snapshot's keys before evaluating, because the SDK
// logs an error for each evaluation of a missing key, and a key another vendor answers is no
// error. The SDK evaluates with `Any?` as the default value's type, which it accepts for a setting
// of every type, and gives the setting's value as the Swift type of its kind.

extension ConfigCatClientSnapshot {
    /// The value of the setting `key` for `user`: a feature flag's Boolean, or a setting's text,
    /// whole number or decimal; `nil` when the config has no such setting, or the SDK can't
    /// evaluate it.
    ///
    /// - Parameters:
    ///   - key: The setting's key.
    ///   - user: Who the setting is evaluated for, or `nil` for no one, which no targeting rule or
    ///     percentage option matches.
    /// - Returns: The value, or `nil`.
    /// - Complexity: O(*n*) in the number of settings, plus the evaluation.
    func flagValue(forKey key: String, user: ConfigCatUser?) -> FlagValue? {
        guard getAllKeys().contains(key) else {
            return nil
        }
        let details = getValueDetails(for: key, defaultValue: Any?.none, user: user)
        guard details.errorCode == .none else {
            return nil
        }
        switch details.value {
        case let value as Bool: return .bool(value)
        case let value as String: return .string(value)
        case let value as Int: return .int(value)
        case let value as Double: return .double(value)
        default: return nil
        }
    }
}
#endif
