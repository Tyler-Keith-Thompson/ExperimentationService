#if canImport(Statsig)
import FeatureFlags
import Foundation
import Statsig

// A key says nothing of whether Statsig knows it as a gate, a dynamic config or an experiment, so
// each lookup tries them in that order. The SDK hashes a name as the response did before it looks
// it up, so plain names work here. Each try reads without an exposure, as a miss mustn't log one
// for a gate or config that doesn't exist; the hit logs its exposure through the SDK's manual
// exposure calls, as its docs say for a value read without one.

extension StatsigClient {
    /// The value Statsig holds for `key`, or `nil` when it holds none.
    ///
    /// A gate answers with whether it passes; a dynamic config or experiment with its parameters
    /// as a structure; `name.parameter` with one parameter of the dynamic config or experiment
    /// `name`.
    ///
    /// - Parameters:
    ///   - key: A gate's name, a dynamic config's or experiment's name, or such a name, a dot, and
    ///     one of its parameters.
    ///   - exposing: Whether to log an exposure for the gate, config or experiment that answers.
    /// - Returns: The value, or `nil`.
    func flagValue(forKey key: String, exposing: Bool) -> FlagValue? {
        let gate = getFeatureGateWithExposureLoggingDisabled(key)
        if gate.evaluationDetails.isRecognized {
            if exposing {
                manuallyLogExposure(gate)
            }
            return .bool(gate.value)
        }
        let config = getConfigWithExposureLoggingDisabled(key)
        if config.evaluationDetails.isRecognized {
            if exposing {
                manuallyLogExposure(config)
            }
            return FlagValue(jsonObject: config.value)
        }
        // The first dot ends the config's name; a config whose own name holds one was found above.
        guard let dot = key.firstIndex(of: ".") else {
            return nil
        }
        let parent = getConfigWithExposureLoggingDisabled(String(key[..<dot]))
        guard parent.evaluationDetails.isRecognized,
              let parameter = parent.value[String(key[key.index(after: dot)...])],
              let value = FlagValue(jsonObject: parameter)
        else {
            return nil
        }
        if exposing {
            manuallyLogExposure(parent)
        }
        return value
    }
}

extension EvaluationDetails {
    /// Whether the value came from the SDK's values, an override or a sticky experiment, rather than
    /// being a default for a name the SDK doesn't hold.
    fileprivate var isRecognized: Bool {
        switch reason {
        case .Recognized, .Sticky, .LocalOverride: true
        case .Unrecognized, .StableIDMismatch, nil: false
        }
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
