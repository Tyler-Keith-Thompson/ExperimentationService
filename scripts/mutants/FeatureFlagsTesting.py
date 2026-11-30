# Planted bugs for FeatureFlagsTesting; run with `just mutate FeatureFlagsTesting`. See scripts/mutate.py.
#
# Each mutant is Mutant(name, file, old, new), where `old` occurs once in
# Sources/FeatureFlagsTesting/<file> (or `nth=` picks one), and mode="stmt" replaces whole
# statements rather than an expression. Every mutant must be caught; one that survives needs a
# test, or a note here saying why it is equivalent to the original.
#
# Known equivalent mutants (they survive by design): none.

TESTS = ["FeatureFlagsTestingTests"]

V = "TestVendor.swift"
T = "FlagValuesTrait.swift"

MUTANTS = [
    # TestVendor
    Mutant("pinignored", V, "PinnedFlagValues.current[key] ?? values.resolve(key, in: context)",
           "values.resolve(key, in: context)"),
    Mutant("pinonly", V, "PinnedFlagValues.current[key] ?? values.resolve(key, in: context)",
           "PinnedFlagValues.current[key]"),
    Mutant("updatedropped", V, "values.updateValue(value, forKey: key)", "values.values[key]"),
    Mutant("removedropped", V, "values.removeValue(forKey: key)", "values.values[key]"),
    Mutant("changesdropped", V, "values.changes", "[String]().async.eraseToAnyAsyncSequence()"),
    Mutant("namedropped", V, "self.name = name", 'self.name = "TestVendor"', mode="stmt"),
    # The flagValues trait
    Mutant("traitpinsnothing", T, "PinnedFlagValues.current.merging(values, uniquingKeysWith: { _, inner in inner })",
           "PinnedFlagValues.current"),
    Mutant("traitdropsouter", T, "PinnedFlagValues.current.merging(values, uniquingKeysWith: { _, inner in inner })", "values"),
    Mutant("outerwins", T, "PinnedFlagValues.current.merging(values, uniquingKeysWith: { _, inner in inner })",
           "PinnedFlagValues.current.merging(values, uniquingKeysWith: { outer, _ in outer })"),
]
