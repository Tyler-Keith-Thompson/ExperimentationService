# Planted bugs for JSONVendorModule; run with `just mutate JSONVendorModule`. See scripts/mutate.py.
#
# Each mutant is Mutant(name, file, old, new), where `old` occurs once in
# Sources/JSONVendorModule/<file> (or `nth=` picks one), and mode="stmt" replaces whole
# statements rather than an expression. Every mutant must be caught; one that survives needs a
# test, or a note here saying why it is equivalent to the original.
#
# Known equivalent mutants (they survive by design): none.

TESTS = ["JSONVendorModuleTests"]

J = "JSONVendor.swift"

MUTANTS = [
    # Loading a document
    Mutant("initignoresdocument", J, "try Self.values(in: document)", "[:]", nth=0),
    Mutant("namedropped", J, "self.name = name", 'self.name = "JSONVendor"', mode="stmt"),
    Mutant("malformedaccepted", J, "throw MalformedDocument()", "return [:]", mode="stmt"),
    # Resolving
    Mutant("answersnothing", J, "store[key]", "nil"),
    Mutant("ignoreskey", J, "store[key]", 'store[""]'),
    Mutant("valuesempty", J, "store.values", "[String: FlagValue]()"),
    # Reloading. Which keys a reload reports is FlagValueStore's, mutated in FeatureFlags.py.
    Mutant("reloadkeepsvalues", J, "store.replaceValues(with: newValues)", "_ = newValues", mode="stmt"),
    # A store made on the spot is released at once, so its `changes` ends before any reload.
    Mutant("changesheardnowhere", J, "store.changes", "FlagValueStore().changes"),
]
