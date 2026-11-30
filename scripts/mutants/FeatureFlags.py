# Planted bugs for FeatureFlags; run with `just mutate FeatureFlags`. See scripts/mutate.py.
#
# Each mutant is Mutant(name, file, old, new), where `old` occurs once in Sources/FeatureFlags/<file>
# (or `nth=` picks one), and mode="stmt" replaces whole statements rather than an expression.
# Every mutant must be caught; one that survives needs a test, or a note here saying why it is
# equivalent to the original.
#
# Known equivalent mutants (they survive by design): none.

TESTS = ["FeatureFlagsTests"]

C = "FlagClient.swift"
V = "FlagValueConvertible.swift"
E = "FlagValue.swift"
S = "StaticVendor.swift"
F = "FeatureFlag.swift"
X = "EvaluationContext.swift"
P = "Vendor.swift"

MUTANTS = [
    # FlagClient
    Mutant("vendorfailureismismatch", C, ".error(.vendorFailure)", ".error(.typeMismatch)"),
    Mutant("vendorfailureisdefault", C, ".error(.vendorFailure)", ".default"),
    Mutant("missingisresolved", C, "FlagEvaluation(value: flag.defaultValue, reason: .default)",
           "FlagEvaluation(value: flag.defaultValue, reason: .resolved)"),
    Mutant("resolvedisdefault", C, "FlagEvaluation(value: try Value(flagValue: answer), reason: .resolved)",
           "FlagEvaluation(value: try Value(flagValue: answer), reason: .default)"),
    # The first mutant writes a second `.error(.typeMismatch)` above the original.
    Mutant("mismatchisvendorfailure", C, ".error(.typeMismatch)", ".error(.vendorFailure)", nth=1),
    Mutant("contextdropped", C, "vendor.resolve(flag.key, in: context)", "vendor.resolve(flag.key, in: EvaluationContext())"),
    Mutant("keydropped", C, "vendor.resolve(flag.key, in: context)", 'vendor.resolve("", in: context)'),
    Mutant("valueofignorescontext", C, "evaluation(of: flag, in: context).value", "evaluation(of: flag).value"),
    # The default contexts go unmutated: a public function's default argument can't call the
    # internal mutant switch. FlagClientTests' "Without a context" test pins them.
    # Scalar conversions. Each stmt mutant keeps its original in the else branch, so the counts of
    # `throw TypeMismatch()` and `self = value` stay put and nth is the original occurrence.
    Mutant("decodableswallows", V, "throw TypeMismatch()", "fatalError()", mode="stmt", nth=0),
    Mutant("boolacceptsanything", V, "throw TypeMismatch()", "self = false\n        return", mode="stmt", nth=1),
    Mutant("stringacceptsanything", V, "throw TypeMismatch()", 'self = ""\n        return', mode="stmt", nth=2),
    Mutant("intacceptsanything", V, "throw TypeMismatch()", "self = 0\n        return", mode="stmt", nth=3),
    Mutant("doubleacceptsanything", V, "throw TypeMismatch()", "self = 0", mode="stmt", nth=4),
    Mutant("boolnegated", V, "self = value", "self = !value", mode="stmt", nth=0),
    Mutant("stringemptied", V, "self = value", 'self = ""', mode="stmt", nth=1),
    Mutant("intoffbyone", V, "self = value", "self = 1 &+ value", mode="stmt", nth=2),
    Mutant("doublenegated", V, "self = value", "self = -value", mode="stmt", nth=3),
    Mutant("doublerefusesint", V, "self = Double(value)", "throw TypeMismatch()", mode="stmt"),
    # FlagValue's JSON
    Mutant("boolencodednegated", E, "try container.encode(value)", "try container.encode(!value)", mode="stmt", nth=0),
    Mutant("intencodedasfraction", E, "try container.encode(value)", "try container.encode(Double(value) + 0.5)", mode="stmt", nth=1),
    Mutant("doubleencodedrounded", E, "try container.encode(value)", "try container.encode(value.rounded())", mode="stmt", nth=2),
    Mutant("stringencodedpadded", E, "try container.encode(value)", 'try container.encode(value + " ")', mode="stmt", nth=3),
    Mutant("listencodedempty", E, "try container.encode(values)", "try container.encode([FlagValue]())", mode="stmt", nth=0),
    Mutant("structureencodedempty", E, "try container.encode(values)", "try container.encode([String: FlagValue]())", mode="stmt", nth=1),
    Mutant("nullencodedasstring", E, "try container.encodeNil()", 'try container.encode("")', mode="stmt"),
    # StaticVendor, FeatureFlag and EvaluationContext
    Mutant("staticanswersnothing", S, "$0[key]", "nil"),
    Mutant("staticignoreskey", S, "$0[key]", "$0.values.first"),
    # StaticVendor's updates. A vendor that reports no change leaves a listener waiting, so those
    # two mutants are caught by the suites' time limit, a minute each.
    Mutant("staticvaluesempty", S, "storage.withLock { $0 }", "[String: FlagValue]()"),
    Mutant("updatestoresnothing", S, "$0.updateValue(value, forKey: key)", "$0[key]"),
    Mutant("removekeepsvalue", S, "$0.removeValue(forKey: key)", "$0[key]"),
    Mutant("updatereturnsnil", S, "return previous", "return nil", mode="stmt", nth=0),
    Mutant("removereturnsnil", S, "return previous", "return nil", mode="stmt", nth=1),
    Mutant("updatereportsnothing", S, "changedKeys.send(key)", "_ = key", mode="stmt", nth=0),
    Mutant("updatereportswrongkey", S, "changedKeys.send(key)", 'changedKeys.send("")', mode="stmt", nth=0),
    Mutant("removereportsnothing", S, "changedKeys.send(key)", "_ = key", mode="stmt", nth=1),
    # FlagClient.values(of:in:)
    Mutant("valuesinitialisdefault", C, "value(of: flag, in: context)", "flag.defaultValue", nth=0),
    Mutant("valueschangeignorescontext", C, "value(of: flag, in: context)", "value(of: flag)", nth=1),
    Mutant("valueschangeisdefault", C, "value(of: flag, in: context)", "flag.defaultValue", nth=1),
    Mutant("valuesanykey", C, "$0 == flag.key", "true"),
    Mutant("valuesnokey", C, "$0 == flag.key", "false"),
    Mutant("valuesrepeat", C, "previous == next", "false"),
    Mutant("valuesneverlisten", C, "vendor.changes.makeAsyncIterator()", "[String]().async.eraseToAnyAsyncSequence().makeAsyncIterator()"),
    # Vendor's default changes. A default that never ends leaves the listener of a vendor without
    # changes waiting, so the suite's time limit catches it.
    Mutant("defaultchangesneverend", P, "[String]().async.eraseToAnyAsyncSequence()",
           "AsyncStream<String> { _ in }.eraseToAnyAsyncSequence()"),
    Mutant("flagkeydropped", F, "self.key = key", 'self.key = ""', mode="stmt"),
    Mutant("targetingkeydropped", X, "self.targetingKey = targetingKey", "self.targetingKey = nil", mode="stmt"),
    Mutant("attributesdropped", X, "self.attributes = attributes", "self.attributes = [:]", mode="stmt"),
]
