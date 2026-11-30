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
I = "InMemoryOverrideStore.swift"
L = "InMemoryLockStore.swift"
B = "InMemoryCircuitBreakerStore.swift"
K = "CircuitBreaker.swift"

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
    # `vendor.resolve(flag.key, in: context)` also captures a lock, further down: nth=0 is the evaluation.
    Mutant("contextdropped", C, "vendor.resolve(flag.key, in: context)", "vendor.resolve(flag.key, in: EvaluationContext())", nth=0),
    Mutant("keydropped", C, "vendor.resolve(flag.key, in: context)", 'vendor.resolve("", in: context)', nth=0),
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
    # FlagClient's overrides
    Mutant("clientdropsoverrides", C, "self.overrides = overrides", "self.overrides = InMemoryOverrideStore()", mode="stmt"),
    Mutant("overrideignored", C, "overrides.value(forKey: flag.key)", "nil"),
    Mutant("overridewrongkey", C, "overrides.value(forKey: flag.key)", 'overrides.value(forKey: "")'),
    Mutant("overridetypeunchecked", C, "try? Value(flagValue: override)", "flag.defaultValue"),
    Mutant("overridereasonresolved", C, "FlagEvaluation(value: value, reason: .override)",
           "FlagEvaluation(value: value, reason: .resolved)"),
    Mutant("setoverrideunchecked", C, "_ = try Value(flagValue: value)", "_ = value", mode="stmt"),
    Mutant("setoverridestoresnothing", C, "overrides.updateValue(value, forKey: flag.key)", "_ = value", mode="stmt"),
    Mutant("setoverridewrongkey", C, "overrides.updateValue(value, forKey: flag.key)",
           'overrides.updateValue(value, forKey: "")', mode="stmt"),
    Mutant("removeoverridenothing", C, "overrides.removeValue(forKey: flag.key)", "_ = flag", mode="stmt"),
    Mutant("removealloverridesnothing", C, "overrides.removeAll()", "_ = overrides", mode="stmt"),
    Mutant("valuesignoreoverrides", C, "overrides.changes.makeAsyncIterator()",
           "[String]().async.eraseToAnyAsyncSequence().makeAsyncIterator()"),
    # InMemoryOverrideStore. `$0[key]` also begins the update and the removal, so nth=0 is the read.
    # As with StaticVendor, a store that reports no change leaves a listener waiting, so those
    # mutants are caught by the suites' time limit.
    Mutant("storeinitempty", I, "storage = Mutex(overrides)", "storage = Mutex([:])", mode="stmt"),
    Mutant("storeanswersnothing", I, "$0[key]", "nil", nth=0),
    Mutant("storeupdatestoresnothing", I, "storage.withLock { $0[key] = value }", "_ = value", mode="stmt"),
    Mutant("storeremovekeepsvalue", I, "storage.withLock { $0[key] = nil }", "_ = key", mode="stmt"),
    Mutant("storeremoveallkeepsvalues", I, "overrides.removeAll()", "_ = overrides", mode="stmt"),
    Mutant("storeremoveallunsorted", I, "overrides.keys.sorted()", "overrides.keys.sorted(by: >)"),
    Mutant("storeremoveallreportsnone", I, "overrides.keys.sorted()", "[String]()"),
    Mutant("storeupdatereportsnothing", I, "changedKeys.send(key)", "_ = key", mode="stmt", nth=0),
    Mutant("storeupdatereportswrongkey", I, "changedKeys.send(key)", 'changedKeys.send("")', mode="stmt", nth=0),
    Mutant("storeremovereportsnothing", I, "changedKeys.send(key)", "_ = key", mode="stmt", nth=1),
    Mutant("storeremoveallreportsnothing", I, "changedKeys.send(key)", "_ = key", mode="stmt", nth=2),
    # FlagClient's locks. nth=0 of `locks.value(forKey: flag.key)` is the evaluation's read;
    # nth=1 of `vendor.resolve(flag.key, in: context)` is the capture's resolve; nth=1 of
    # `try? Value(flagValue: answer)` is FeatureFlag.value(lockedAt:)'s, below the capture's check;
    # nth=2 of `value(of: flag, in: context)` is lock(_:in:)'s return, after the stream's two.
    # lock(_:in:)'s return ignoring its context would be equivalent: the flag is locked by then,
    # so the vendor isn't asked. The default context is a default argument, which can't be
    # mutated; FlagClientLockTests' "Without a context" test pins it.
    Mutant("clientdropslocks", C, "self.locks = locks", "self.locks = InMemoryLockStore()", mode="stmt"),
    Mutant("lockignored", C, "locks.value(forKey: flag.key)", "nil", nth=0),
    Mutant("lockwrongkey", C, "locks.value(forKey: flag.key)", 'locks.value(forKey: "")', nth=0),
    Mutant("lockreasonresolved", C, "FlagEvaluation(value: value, reason: .locked)",
           "FlagEvaluation(value: value, reason: .resolved)"),
    Mutant("lockedtypeunchecked", C, "try? Value(flagValue: answer)", "defaultValue", nth=1),
    # The last `defaultValue`: the four in the file, and one more from each of the five mutants above
    # that write it.
    Mutant("lockeddefaultskipped", C, "defaultValue", "nil", nth=8),
    Mutant("lockalwaysrecaptures", C, "locks.value(forKey: flag.key).flatMap(flag.value(lockedAt:)) == nil", "true"),
    Mutant("locknevercaptures", C, "locks.value(forKey: flag.key).flatMap(flag.value(lockedAt:)) == nil", "false"),
    Mutant("lockstoresnothing", C, "locks.updateValue(lockedValue(of: flag, in: context), forKey: flag.key)", "_ = flag",
           mode="stmt"),
    Mutant("lockwrongstorekey", C, "locks.updateValue(lockedValue(of: flag, in: context), forKey: flag.key)",
           'locks.updateValue(lockedValue(of: flag, in: context), forKey: "")', mode="stmt"),
    # lockwrongstorekey writes a copy of the capture above the original, which is nth=1.
    Mutant("lockalwaysdefault", C, "lockedValue(of: flag, in: context)", ".default", nth=1),
    Mutant("lockreturnsdefault", C, "value(of: flag, in: context)", "flag.defaultValue", nth=2),
    Mutant("lockcaptureignorescontext", C, "vendor.resolve(flag.key, in: context)",
           "vendor.resolve(flag.key, in: EvaluationContext())", nth=1),
    Mutant("lockcapturewrongkey", C, "vendor.resolve(flag.key, in: context)", 'vendor.resolve("", in: context)', nth=1),
    Mutant("lockcaptureignorestype", C, "(try? Value(flagValue: answer)) != nil", "true"),
    Mutant("lockcapturedropsanswer", C, "return .value(answer)", "return .default", mode="stmt"),
    Mutant("unlocknothing", C, "locks.removeValue(forKey: flag.key)", "_ = flag", mode="stmt"),
    Mutant("valuesignorelocks", C, "locks.changes.makeAsyncIterator()",
           "[String]().async.eraseToAnyAsyncSequence().makeAsyncIterator()"),
    # InMemoryLockStore, as InMemoryOverrideStore above.
    Mutant("lockstoreinitempty", L, "storage = Mutex(locks)", "storage = Mutex([:])", mode="stmt"),
    Mutant("lockstoreanswersnothing", L, "$0[key]", "nil", nth=0),
    Mutant("lockstoreupdatestoresnothing", L, "storage.withLock { $0[key] = value }", "_ = value", mode="stmt"),
    Mutant("lockstoreremovekeepsvalue", L, "storage.withLock { $0[key] = nil }", "_ = key", mode="stmt"),
    Mutant("lockstoreremoveallkeepsvalues", L, "locks.removeAll()", "_ = locks", mode="stmt"),
    Mutant("lockstoreremoveallunsorted", L, "locks.keys.sorted()", "locks.keys.sorted(by: >)"),
    Mutant("lockstoreremoveallreportsnone", L, "locks.keys.sorted()", "[String]()"),
    Mutant("lockstoreupdatereportsnothing", L, "changedKeys.send(key)", "_ = key", mode="stmt", nth=0),
    Mutant("lockstoreupdatereportswrongkey", L, "changedKeys.send(key)", 'changedKeys.send("")', mode="stmt", nth=0),
    Mutant("lockstoreremovereportsnothing", L, "changedKeys.send(key)", "_ = key", mode="stmt", nth=1),
    Mutant("lockstoreremoveallreportsnothing", L, "changedKeys.send(key)", "_ = key", mode="stmt", nth=2),
    # Vendor's default changes. A default that never ends leaves the listener of a vendor without
    # changes waiting, so the suite's time limit catches it.
    Mutant("defaultchangesneverend", P, "[String]().async.eraseToAnyAsyncSequence()",
           "AsyncStream<String> { _ in }.eraseToAnyAsyncSequence()"),
    Mutant("flagkeydropped", F, "self.key = key", 'self.key = ""', mode="stmt"),
    Mutant("targetingkeydropped", X, "self.targetingKey = targetingKey", "self.targetingKey = nil", mode="stmt"),
    Mutant("attributesdropped", X, "self.attributes = attributes", "self.attributes = [:]", mode="stmt"),
    # Circuit breakers, after every mutant above, so none of those moves. A mutant whose `new`
    # repeats the next one's `old` leaves the original as the second copy, which that one picks
    # with nth=1.
    Mutant("clientdropsbreakers", C, "self.breakers = breakers", "self.breakers = InMemoryCircuitBreakerStore()",
           mode="stmt"),
    Mutant("breakerignored", C, "flag.offValue(trippedIn: breakers)", "nil"),
    Mutant("breakerreasonoverride", C, "FlagEvaluation(value: offValue, reason: .circuitBreaker)",
           "FlagEvaluation(value: offValue, reason: .override)"),
    Mutant("breakeroffisdefault", C, "FlagEvaluation(value: offValue, reason: .circuitBreaker)",
           "FlagEvaluation(value: flag.defaultValue, reason: .circuitBreaker)"),
    Mutant("breakerlastguardwins", C, "guards.first { breakers.state(of: $0.breaker) == .tripped }?.offValue",
           "guards.last { breakers.state(of: $0.breaker) == .tripped }?.offValue"),
    Mutant("breakeranyguard", C, "breakers.state(of: $0.breaker) == .tripped", "true", nth=1),
    Mutant("breakerwrongbreaker", C, "$0.breaker", 'CircuitBreaker("")', nth=1),
    Mutant("valuesignorebreakers", C, "breakers.changes.makeAsyncIterator()",
           "[String]().async.eraseToAnyAsyncSequence().makeAsyncIterator()", nth=0),
    Mutant("valuesanybreaker", C, "breakerNames.contains($0)", "true"),
    Mutant("valuesnobreaker", C, "breakerNames.contains($0)", "false"),
    Mutant("stateignoresstore", C, "breakers.state(of: breaker)", ".reset"),
    # nth=1 of the changes' iterator is states(of:)'s, after values(of:in:)'s.
    Mutant("statesneverlisten", C, "breakers.changes.makeAsyncIterator()",
           "[String]().async.eraseToAnyAsyncSequence().makeAsyncIterator()", nth=1),
    Mutant("statesinitialreset", C, "Just(state(of: breaker))", "Just(CircuitBreaker.State.reset)"),
    # `state(of: breaker)` is state(of:)'s body, then the stream's initial read, then its read after
    # each change.
    Mutant("stateschangeisreset", C, "state(of: breaker)", "CircuitBreaker.State.reset", nth=2),
    Mutant("statesanyname", C, "$0 == breaker.name", "true"),
    Mutant("statesnoname", C, "$0 == breaker.name", "false"),
    Mutant("statesrepeat", C, "previousState == nextState", "false"),
    Mutant("resetnothing", C, "breakers.updateState(.reset, of: breaker)", "_ = breaker", mode="stmt"),
    Mutant("tripnothing", C, "breakers.updateState(.tripped, of: breaker)", "_ = breaker", mode="stmt"),
    Mutant("tripresets", C, "breakers.updateState(.tripped, of: breaker)", "breakers.updateState(.reset, of: breaker)",
           mode="stmt"),
    # FeatureFlag's guards
    Mutant("guardeddropsbreaker", F, "guards + [Guard(breaker: breaker, offValue: offValue)]", "guards"),
    Mutant("guardedreplacesguards", F, "guards + [Guard(breaker: breaker, offValue: offValue)]",
           "[Guard(breaker: breaker, offValue: offValue)]"),
    Mutant("guardedprepends", F, "guards + [Guard(breaker: breaker, offValue: offValue)]",
           "[Guard(breaker: breaker, offValue: offValue)] + guards"),
    Mutant("flagguardsdropped", F, "self.guards = guards", "self.guards = []", mode="stmt"),
    Mutant("breakernamedropped", K, "self.name = name", 'self.name = ""', mode="stmt"),
    # InMemoryCircuitBreakerStore. As with the other stores, a store that reports no change leaves
    # a listener waiting, so those mutants are caught by the suites' time limit.
    Mutant("breakerstoreinitempty", B, "storage = Mutex(tripped)", "storage = Mutex([])", mode="stmt"),
    Mutant("breakerstorealwaystripped", B, "storage.withLock { $0.contains(breaker) } ? .tripped : .reset",
           "CircuitBreaker.State.tripped"),
    Mutant("breakerstorealwaysreset", B, "storage.withLock { $0.contains(breaker) }", "false"),
    Mutant("breakerstoretripnothing", B, "tripped.insert(breaker).inserted", "false"),
    Mutant("breakerstoreresetnothing", B, "tripped.remove(breaker) != nil", "false"),
    Mutant("breakerstorealwaysreports", B, "if changed {\n            changedNames.send(breaker.name)\n        }",
           "changedNames.send(breaker.name)", mode="stmt"),
    Mutant("breakerstorereportsnothing", B, "changedNames.send(breaker.name)", "_ = breaker", mode="stmt", nth=1),
    Mutant("breakerstorereportswrongname", B, "changedNames.send(breaker.name)", 'changedNames.send("")', mode="stmt",
           nth=1),
    # Experiment and FlagClient's experiment methods
    Mutant("experimentkeydropped", "Experiment.swift", "FeatureFlag(key, default: control)", 'FeatureFlag("", default: control)'),
    Mutant("experimentkeyempty", "Experiment.swift", "flag.key", '""'),
    Mutant("experimentunguarded", "Experiment.swift", "Experiment(flag: flag.guarded(by: breaker, whenTripped: control))", "self"),
    Mutant("assignmentignorescontext", "FlagClient+Experiment.swift", "evaluation(of: experiment.flag, in: context)",
           "evaluation(of: experiment.flag)"),
    Mutant("variantignorescontext", "FlagClient+Experiment.swift", "assignment(of: experiment, in: context).value",
           "assignment(of: experiment).value"),
    Mutant("variantsignorecontext", "FlagClient+Experiment.swift", "values(of: experiment.flag, in: context)",
           "values(of: experiment.flag)"),
]
