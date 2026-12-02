#if canImport(SwiftUI)
import DebugDrawerFeatureFlagsPlugin
import FeatureFlags

extension FlagClientProvider {
    /// A flag or experiment the drawer lists: its key, how to show it, and how its values read as
    /// the drawer's Boolean, number and string values.
    ///
    /// Make one with `flag(_:title:detail:)`, for a flag of `Bool`, `Int`, `Double`, `String` or a
    /// string-backed type, or with `experiment(_:title:detail:)`. Mark a static property or a global
    /// holding one with LinkerSets' `@LinkerSetEntry(kind: 0x6573_666C)` (`"esfl"`) to register it,
    /// so ``FlagClientProvider/init(client:context:)`` lists it.
    public struct Entry: Sendable {
        /// The flag's key.
        public let key: String
        /// What the drawer shows for the flag; its key when `nil`.
        public let title: String?
        /// A line about what the flag controls.
        public let detail: String?
        // The variants the detail line names, for an experiment whose variants are known.
        let variants: [String]
        let evaluate: @Sendable (FlagClient, EvaluationContext) -> DrawerEvaluation
        let override: @Sendable (FlagClient, FeatureFlagValue) throws(TypeMismatch) -> Void
        let removeOverride: @Sendable (FlagClient) -> Void

        private init<Value>(
            _ flag: FeatureFlags.FeatureFlag<Value>,
            title: String?,
            detail: String?,
            variants: [String],
            drawerValue: @escaping @Sendable (Value) -> FeatureFlagValue,
            flagValue: @escaping @Sendable (FeatureFlagValue) -> FlagValue?
        ) {
            key = flag.key
            self.title = title
            self.detail = detail
            self.variants = variants
            evaluate = { client, context in
                let evaluation = client.evaluation(of: flag, in: context)
                return DrawerEvaluation(value: drawerValue(evaluation.value), reason: evaluation.reason.text)
            }
            override = { client, value throws(TypeMismatch) in
                guard let flagValue = flagValue(value) else {
                    throw TypeMismatch()
                }
                try client.setOverride(flagValue, for: flag)
            }
            removeOverride = { client in
                client.removeOverride(for: flag)
            }
        }

        /// An on-off flag, which the drawer shows as a switch.
        ///
        /// - Parameters:
        ///   - flag: The flag.
        ///   - title: What the drawer shows for the flag; its key unless given.
        ///   - detail: A line about what the flag controls.
        /// - Returns: The flag's entry.
        public static func flag(_ flag: FeatureFlags.FeatureFlag<Bool>, title: String? = nil, detail: String? = nil) -> Entry {
            Entry(flag, title: title, detail: detail, variants: [], drawerValue: FeatureFlagValue.bool, flagValue: Entry.boolean)
        }

        /// A whole-number flag, which the drawer shows as a number field. An override that isn't
        /// a whole number is dropped.
        ///
        /// - Parameters:
        ///   - flag: The flag.
        ///   - title: What the drawer shows for the flag; its key unless given.
        ///   - detail: A line about what the flag controls.
        /// - Returns: The flag's entry.
        public static func flag(_ flag: FeatureFlags.FeatureFlag<Int>, title: String? = nil, detail: String? = nil) -> Entry {
            Entry(flag, title: title, detail: detail, variants: [], drawerValue: { .number(Double($0)) }, flagValue: Entry.wholeNumber)
        }

        /// A numeric flag, which the drawer shows as a number field.
        ///
        /// - Parameters:
        ///   - flag: The flag.
        ///   - title: What the drawer shows for the flag; its key unless given.
        ///   - detail: A line about what the flag controls.
        /// - Returns: The flag's entry.
        public static func flag(_ flag: FeatureFlags.FeatureFlag<Double>, title: String? = nil, detail: String? = nil) -> Entry {
            Entry(flag, title: title, detail: detail, variants: [], drawerValue: FeatureFlagValue.number, flagValue: Entry.number)
        }

        /// A text flag, which the drawer shows as a text field.
        ///
        /// - Parameters:
        ///   - flag: The flag.
        ///   - title: What the drawer shows for the flag; its key unless given.
        ///   - detail: A line about what the flag controls.
        /// - Returns: The flag's entry.
        public static func flag(_ flag: FeatureFlags.FeatureFlag<String>, title: String? = nil, detail: String? = nil) -> Entry {
            Entry(flag, title: title, detail: detail, variants: [], drawerValue: FeatureFlagValue.string, flagValue: Entry.text)
        }

        /// A flag of a string-backed type, such as an enum, which the drawer shows as a text field
        /// of its raw value. An override the type has no value for is dropped.
        ///
        /// - Parameters:
        ///   - flag: The flag.
        ///   - title: What the drawer shows for the flag; its key unless given.
        ///   - detail: A line about what the flag controls.
        /// - Returns: The flag's entry.
        public static func flag<Value: RawRepresentable>(
            _ flag: FeatureFlags.FeatureFlag<Value>,
            title: String? = nil,
            detail: String? = nil
        ) -> Entry where Value.RawValue == String {
            Entry(flag, title: title, detail: detail, variants: [], drawerValue: { .string($0.rawValue) }, flagValue: Entry.text)
        }

        /// An experiment whose variants are string-backed, which the drawer shows as a text field
        /// of the assigned variant's raw value. An override naming no variant is dropped.
        ///
        /// - Parameters:
        ///   - experiment: The experiment.
        ///   - title: What the drawer shows for the experiment; its key unless given.
        ///   - detail: A line about what the experiment tests.
        /// - Returns: The experiment's entry.
        public static func experiment<Variant: RawRepresentable>(
            _ experiment: Experiment<Variant>,
            title: String? = nil,
            detail: String? = nil
        ) -> Entry where Variant.RawValue == String {
            Entry(experiment.flag, title: title, detail: detail, variants: [], drawerValue: { .string($0.rawValue) }, flagValue: Entry.text)
        }

        /// An experiment whose variants are the cases of a string-backed enum, which the drawer
        /// shows as a text field of the assigned variant's raw value, naming every variant in the
        /// detail line. An override naming no variant is dropped.
        ///
        /// - Parameters:
        ///   - experiment: The experiment.
        ///   - title: What the drawer shows for the experiment; its key unless given.
        ///   - detail: A line about what the experiment tests.
        /// - Returns: The experiment's entry.
        public static func experiment<Variant: RawRepresentable & CaseIterable>(
            _ experiment: Experiment<Variant>,
            title: String? = nil,
            detail: String? = nil
        ) -> Entry where Variant.RawValue == String {
            Entry(
                experiment.flag,
                title: title,
                detail: detail,
                variants: Variant.allCases.map(\.rawValue),
                drawerValue: { .string($0.rawValue) },
                flagValue: Entry.text
            )
        }

        /// `entries` in the order the drawer lists registered ones: by title, or key where an entry
        /// has none, ignoring case, then by key.
        ///
        /// - Complexity: O(*n* log *n*).
        static func inDisplayOrder(_ entries: [Entry]) -> [Entry] {
            // Registrations come back in link order, which nobody chooses, so they are sorted by
            // what a person reads in the list. The key breaks ties, as keys are unique.
            entries.sorted { ($0.displayName.lowercased(), $0.key) < ($1.displayName.lowercased(), $1.key) }
        }

        /// The detail line the drawer shows: the entry's own detail, why the flag has its value,
        /// and the variants it can have.
        func detail(reason: String) -> String {
            let variantsLine = variants.isEmpty ? nil : "Variants: \(variants.joined(separator: ", "))"
            return [detail, "Reason: \(reason)", variantsLine].compactMap(\.self).joined(separator: "\n")
        }

        private static func boolean(_ value: FeatureFlagValue) -> FlagValue? {
            guard case .bool(let isOn) = value else { return nil }
            return .bool(isOn)
        }

        private static func wholeNumber(_ value: FeatureFlagValue) -> FlagValue? {
            guard case .number(let number) = value, let whole = Int(exactly: number) else { return nil }
            return .int(whole)
        }

        private static func number(_ value: FeatureFlagValue) -> FlagValue? {
            guard case .number(let number) = value else { return nil }
            return .double(number)
        }

        private static func text(_ value: FeatureFlagValue) -> FlagValue? {
            guard case .string(let text) = value else { return nil }
            return .string(text)
        }
    }
}

/// A flag's value as the drawer shows it, and why the flag has it.
struct DrawerEvaluation {
    let value: FeatureFlagValue
    let reason: String
}

extension FlagClientProvider.Entry {
    /// What the drawer shows for the entry: its title, else its key.
    fileprivate var displayName: String {
        title ?? key
    }
}

extension FlagEvaluation.Reason {
    /// Why the flag has its value, as the drawer says it.
    fileprivate var text: String {
        switch self {
        case .circuitBreaker: "a circuit breaker is tripped"
        case .override: "overridden"
        case .locked: "locked while its feature runs"
        case .resolved(let vendor): "resolved by \(vendor)"
        case .default: "no vendor answered, so the default"
        case .error(.vendorNotReady): "a vendor hadn't loaded yet, so the default"
        case .error(.vendorFailure): "a vendor failed, so the default"
        case .error(.typeMismatch): "a vendor answered with another type, so the default"
        }
    }
}
#endif
