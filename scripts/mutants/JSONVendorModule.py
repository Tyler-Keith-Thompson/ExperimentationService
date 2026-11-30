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
    Mutant("answersnothing", J, "$0[key]", "nil"),
    Mutant("ignoreskey", J, "$0[key]", "$0.values.first"),
    # Reloading
    Mutant("reloadkeepsvalues", J, "values = newValues", "_ = newValues", mode="stmt"),
    Mutant("reloadreportsnothing", J, "changedKeys.send(key)", "_ = key", mode="stmt"),
    Mutant("reloadreportstwice", J, "changedKeys.send(key)", "changedKeys.send(key)\n            changedKeys.send(key)", mode="stmt"),
    Mutant("changesheardnowhere", J, "changedKeys.eraseToAnyAsyncSequence()",
           "PassthroughSubject<String>().eraseToAnyAsyncSequence()"),
    Mutant("diffagainstitself", J, "values.keysDiffering(from: newValues)", "newValues.keysDiffering(from: newValues)"),
    # The keys a reload changes
    Mutant("reportsunchanged", J, "self[$0] != other[$0]", "true"),
    Mutant("missesremoved", J, "Set(keys).union(other.keys)", "Set(other.keys)"),
    Mutant("missesadded", J, "Set(keys).union(other.keys)", "Set(keys)"),
    Mutant("reportsdescending", J, "differing.sorted()", "differing.sorted(by: >)"),
]
