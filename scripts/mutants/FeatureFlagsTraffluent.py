# Planted bugs for FeatureFlagsTraffluent; run with `just mutate FeatureFlagsTraffluent`. See
# scripts/mutate.py.
#
# Each mutant is Mutant(name, file, old, new), where `old` occurs once in
# Sources/FeatureFlagsTraffluent/<file> (or `nth=` picks one), and mode="stmt" replaces whole
# statements rather than an expression. Every mutant must be caught; one that survives needs a
# test, or a note here saying why it is equivalent to the original.
#
# Known equivalent mutants (they survive by design), so not planted:
# - TrackerExposureReporter.report's `?? true`, the status without a consent, made `?? false`:
#   without a consent every exposure is kept and checked with the same status, so
#   `last.wasGranted || !isGranted` is true either way.

TESTS = ["FeatureFlagsTraffluentTests"]

E = "FlagExposed.swift"
R = "TrackerExposureReporter.swift"

MUTANTS = [
    # FlagExposed: each property from the exposure
    Mutant("keyemptied", E, "key = exposure.key", 'key = ""', mode="stmt"),
    Mutant("valuenull", E, "value = exposure.value", "value = .null", mode="stmt"),
    Mutant("reasondefault", E, "reason = Reason(exposure.reason)", "reason = .default", mode="stmt"),
    Mutant("vendordropped", E, "vendor = exposure.reason.vendor", "vendor = nil", mode="stmt"),
    Mutant("errorcodedropped", E, "errorCode = exposure.reason.errorCode.map(ErrorCode.init)", "errorCode = nil", mode="stmt"),
    Mutant("kindflag", E, "kind = Kind(exposure.kind)", "kind = .flag", mode="stmt"),
    Mutant("targetingkeydropped", E, "targetingKey = exposure.targetingKey.map(Sensitive.init)", "targetingKey = nil", mode="stmt"),
    # The reason map. The error case first, whose replacement lands after the default case, so
    # the default case's own assignment stays nth=0; the rest become `.error`, already mutated.
    Mutant("errorisdefault", E, "self = .error", "self = .default", mode="stmt"),
    Mutant("defaultiserror", E, "self = .default", "self = .error", mode="stmt", nth=0),
    Mutant("resolvediserror", E, "self = .resolved", "self = .error", mode="stmt"),
    Mutant("lockediserror", E, "self = .locked", "self = .error", mode="stmt"),
    Mutant("overrideiserror", E, "self = .override", "self = .error", mode="stmt"),
    Mutant("breakeriserror", E, "self = .circuitBreaker", "self = .error", mode="stmt"),
    # The code map, from the last case up, so each replacement lands after the cases still to come.
    Mutant("mismatchisnotready", E, "self = .typeMismatch", "self = .vendorNotReady", mode="stmt"),
    Mutant("failureisnotready", E, "self = .vendorFailure", "self = .vendorNotReady", mode="stmt"),
    Mutant("notreadyisfailure", E, "self = .vendorNotReady", "self = .vendorFailure", mode="stmt", nth=0),
    # The kind map, experiment first, whose replacement lands after the flag case.
    Mutant("experimentisflag", E, "self = .experiment", "self = .flag", mode="stmt"),
    Mutant("flagisexperiment", E, "self = .flag", "self = .experiment", mode="stmt", nth=0),
    Mutant("vendornevernamed", E, "if case .resolved(let vendor) = self { return vendor }", "_ = self", mode="stmt"),
    Mutant("codeneverread", E, "if case .error(let code) = self { return code }", "_ = self", mode="stmt"),
    # TrackerExposureReporter: dedupe and tracking. The whole skip first, so the mutants inside
    # it find their text once, in its else branch.
    Mutant("nodedupe", R, """if let last = state.exposures[subject], last.exposure.isSameRead(as: exposure), last.wasGranted || !isGranted {
                return
            }""", "_ = subject", mode="stmt"),
    Mutant("lastnotkept", R, "state.exposures[subject] = TrackedExposure(exposure: exposure, wasGranted: isGranted)",
           "_ = subject", mode="stmt"),
    Mutant("subjectignorestargetingkey", R, "Subject(key: exposure.key, targetingKey: exposure.targetingKey)",
           "Subject(key: exposure.key, targetingKey: nil)"),
    Mutant("subjectignoreskey", R, "Subject(key: exposure.key, targetingKey: exposure.targetingKey)",
           'Subject(key: "", targetingKey: exposure.targetingKey)'),
    Mutant("tracksnothing", R, "tracker.track(FlagExposed(exposure))", "_ = exposure", mode="stmt"),
    Mutant("anyreadissame", R, "last.exposure.isSameRead(as: exposure)", "true"),
    Mutant("noreadissame", R, "last.exposure.isSameRead(as: exposure)", "false"),
    # Consent: what was tracked before the grant is tracked again after it, once.
    Mutant("grantforgetsnothing", R, "last.wasGranted || !isGranted", "true"),
    Mutant("ungrantedtracksagain", R, "last.wasGranted || !isGranted", "last.wasGranted"),
    Mutant("keptasgranted", R, "TrackedExposure(exposure: exposure, wasGranted: isGranted)",
           "TrackedExposure(exposure: exposure, wasGranted: true)"),
    Mutant("keptasungranted", R, "TrackedExposure(exposure: exposure, wasGranted: isGranted)",
           "TrackedExposure(exposure: exposure, wasGranted: false)"),
    Mutant("undecidedisgranted", R, "$0.status(of: FlagExposed.consentCategory) == .granted",
           "$0.status(of: FlagExposed.consentCategory) != .denied"),
    Mutant("consentdropped", R, "self.consent = consent", "self.consent = nil", mode="stmt", nth=0),
    # The mutant above keeps its original in its else branch, so nth=1 is still the second init's.
    Mutant("sessionconsentdropped", R, "self.consent = consent", "self.consent = nil", mode="stmt", nth=1),
    # Sessions: forget once a record of another session comes, and only then.
    Mutant("sessionenricherdropped", R, "makeTracker(tracked.sessionChanges)", "makeTracker(Enricher { _ in })"),
    Mutant("everyrecordnewsession", R, "context[SessionKey.self]", "Optional(UUID())"),
    Mutant("sessionchangekeeps", R, "state.exposures.removeAll()", "_ = state", mode="stmt"),
    Mutant("samesessionforgets", R, "current != session", "true"),
    Mutant("sessionneverchanges", R, "current != session", "false"),
    Mutant("sessionnotkept", R, "state.session = session", "_ = session", mode="stmt"),
    # Equality of reads and values.
    Mutant("reasonignored", R, "reason == other.reason", "true"),
    Mutant("kindignored", R, "kind == other.kind", "true"),
    Mutant("valueignored", R, "value.isSame(as: other.value)", "true"),
    Mutant("equaldoublesdiffer", R, "value == otherValue || (value.isNaN && otherValue.isNaN)", "(value.isNaN && otherValue.isNaN)"),
    Mutant("nandiffers", R, "value == otherValue || (value.isNaN && otherValue.isNaN)", "value == otherValue"),
    # nth=0 of the count check is the list's, nth=1 the structure's; the list's mutant keeps its
    # original in the else branch, so the structure's stays nth=1.
    Mutant("listcountignored", R, "values.count == otherValues.count", "true", nth=0),
    Mutant("listelementsignored", R, "zip(values, otherValues).allSatisfy { $0.isSame(as: $1) }", "true"),
    Mutant("structurecountignored", R, "values.count == otherValues.count", "true", nth=1),
    Mutant("structuremissingkeysame", R, "otherValues[key].map(value.isSame(as:)) ?? false", "otherValues[key].map(value.isSame(as:)) ?? true"),
    Mutant("structurevaluesignored", R, "otherValues[key].map(value.isSame(as:)) ?? false", "otherValues[key] != nil"),
    Mutant("otherwiseneverequal", R, "self == other", "false"),
    Mutant("otherwisealwaysequal", R, "self == other", "true"),
]
