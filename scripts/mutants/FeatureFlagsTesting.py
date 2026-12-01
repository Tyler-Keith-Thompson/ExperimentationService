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
C = "VendorConformance.swift"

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
    # VendorConformance
    Mutant("stalenotchecked", C, "!report.resolvesTo(markedValues[report.key])", "false"),
    Mutant("missingnotchecked", C, "!heard.reportedKeys.contains(key)", "false"),
    Mutant("unchangednotchecked", C, "!changedKeys.contains(key)", "false"),
    Mutant("duplicatesnotchecked", C, "count > 1", "false"),
    Mutant("replacementskipped", C, "try await replaceValues(of: vendor, with: Self.replacedValues)", "", mode="stmt"),
    Mutant("releasenotchecked", C, "try await checkRelease(sourceLocation: sourceLocation)", "", mode="stmt"),
    Mutant("releaseaftercancel", C, "guard !Task.isCancelled else { return }", "", mode="stmt"),
    Mutant("releasethrowswallowed", C, "while try await changes.next() != nil {}",
           "while (try? await changes.next()) != nil {}", mode="stmt"),
    Mutant("cancelisended", C, "Task.isCancelled ? .cancelled : .ended", ".ended"),
    Mutant("throwisended", C, "Task.isCancelled ? .cancelled : .threw(error)", ".ended"),
    Mutant("stepmislabeled", C, '"makeVendor"', '"replaceValues"'),
    # `old` here is the full expression throwisended wraps; it still occurs once inside that wrapper.
    Mutant("cancelthrowisthrow", C, "Task.isCancelled ? .cancelled : .threw(error)", ".threw(error)"),
    # The release check's `if Task.isCancelled`, the second occurrence; no mutant above adds one.
    Mutant("releasecancelignored", C, "Task.isCancelled", "false", nth=1),
    # Last, because its `new` adds an occurrence of `Task.isCancelled`.
    Mutant("releasecancelthrowisthrow", C, "Task.isCancelled", "Task.isCancelled && thrown == nil", nth=1),
]
