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
A = "VendorAnswer.swift"
R = "FlagClient+CircuitBreakers.swift"
V = "FlagValueConvertible.swift"
E = "FlagValue.swift"
S = "StaticVendor.swift"
G = "FlagValueStore.swift"
F = "FeatureFlag.swift"
X = "EvaluationContext.swift"
P = "Vendor.swift"
I = "InMemoryOverrideStore.swift"
L = "InMemoryLockStore.swift"
B = "InMemoryCircuitBreakerStore.swift"
K = "CircuitBreaker.swift"
XR = "FlagClient+Exposures.swift"
XE = "Exposure.swift"
M = "Merge.swift"

# The whole throw statement of FlagValue's init(from:), as it spans lines.
NO_SHAPE_THROW = """throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Not null, a Boolean, a number, text, an array or an object."
            )"""

MUTANTS = [
    # FlagClient: one vendor's answer (Vendor.answer(for:in:), in VendorAnswer.swift)
    Mutant("vendorfailureismismatch", A, ".failed(.vendorFailure)", ".failed(.typeMismatch)"),
    Mutant("vendorfailureismissing", A, ".failed(.vendorFailure)", ".missing", nth=0),
    Mutant("missingisresolved", A, "return .missing", "return .usable(flag.defaultValue)", mode="stmt"),
    Mutant("usableismissing", A, "return .usable(try Value(flagValue: answer))", "return .missing", mode="stmt"),
    # The first mutant writes a second `.failed(.typeMismatch)` above the original.
    Mutant("mismatchisvendorfailure", A, ".failed(.typeMismatch)", ".failed(.vendorFailure)", nth=1),
    # A vendor that isn't ready and one that failed each give their own code. notreadyisfailure
    # writes a `.failed(.vendorFailure)` above the thrown failure's, and mismatchisvendorfailure one
    # below it, so nth=1 is the original.
    Mutant("notreadyisfailure", A, ".failed(.vendorNotReady)", ".failed(.vendorFailure)"),
    Mutant("notreadyismissing", A, ".failed(.vendorNotReady)", ".missing"),
    Mutant("failureisnotready", A, ".failed(.vendorFailure)", ".failed(.vendorNotReady)", nth=1),
    Mutant("contextdropped", A, "resolve(flag.key, in: context)", "resolve(flag.key, in: EvaluationContext())"),
    Mutant("keydropped", A, "resolve(flag.key, in: context)", 'resolve("", in: context)'),
    # FlagClient's vendors in priority order
    Mutant("initdropsvendors", C, "self.vendors = vendors", "self.vendors = []", mode="stmt"),
    Mutant("singlevendordropped", C,
           "self.init(vendors: [vendor], overrides: overrides, locks: locks, breakers: breakers, reporter: reporter)",
           "self.init(vendors: [], overrides: overrides, locks: locks, breakers: breakers, reporter: reporter)", mode="stmt"),
    Mutant("singlevendordropsreporter", C,
           "self.init(vendors: [vendor], overrides: overrides, locks: locks, breakers: breakers, reporter: reporter)",
           "self.init(vendors: [vendor], overrides: overrides, locks: locks, breakers: breakers, reporter: nil)", mode="stmt"),
    Mutant("initdropsreporter", C, "self.reporter = reporter", "self.reporter = nil", mode="stmt"),
    Mutant("resolvedisdefault", C, ".resolved(by: vendor.name)", ".default"),
    Mutant("resolvedwrongname", C, "vendor.name", '""'),
    # nth=21 of `vendors` (doc comments included, and the three mutants above) is the evaluation's
    # `for vendor in vendors`.
    Mutant("lastvendorfirst", C, "vendors", "Array(vendors.reversed())", nth=21),
    Mutant("missingstops", C, "continue", "return FlagEvaluation(value: flag.defaultValue, reason: .default)",
           mode="stmt"),
    Mutant("failurestops", C, "firstFailure = firstFailure ?? failure",
           "return FlagEvaluation(value: flag.defaultValue, reason: .error(failure))", mode="stmt"),
    Mutant("lastfailurewins", C, "firstFailure = firstFailure ?? failure", "firstFailure = failure", mode="stmt"),
    Mutant("failureforgotten", C, "firstFailure = firstFailure ?? failure", "_ = failure", mode="stmt"),
    Mutant("failureisdefault", C, "firstFailure.map { .error($0) } ?? .default", ".default"),
    Mutant("defaultisfailure", C, "firstFailure.map { .error($0) } ?? .default",
           "firstFailure.map { .error($0) } ?? .error(.vendorFailure)"),
    Mutant("valueofignorescontext", C, "reported(evaluation(of: flag, in: context), of: flag.key, as: .flag, in: context).value",
           "reported(evaluation(of: flag), of: flag.key, as: .flag, in: context).value"),
    Mutant("valueofexperimentkind", C, "reported(evaluation(of: flag, in: context), of: flag.key, as: .flag, in: context).value",
           "reported(evaluation(of: flag, in: context), of: flag.key, as: .experiment, in: context).value"),
    Mutant("valueofnotreported", C, "reported(evaluation(of: flag, in: context), of: flag.key, as: .flag, in: context).value",
           "evaluation(of: flag, in: context).value"),
    # The default contexts go unmutated: a public function's default argument can't call the
    # internal mutant switch. FlagClientTests' "Without a context" test pins them.
    # Scalar conversions. Each stmt mutant keeps its original in the else branch, so the counts of
    # `throw TypeMismatch()` and `self = value` stay put and nth is the original occurrence.
    Mutant("decodableswallows", V, "throw TypeMismatch()", "fatalError()", mode="stmt", nth=0),
    # nth=1 is the Encodable default's flagValue, which comes before Bool's init.
    Mutant("encodableswallows", V, "throw TypeMismatch()", "return .null", mode="stmt", nth=1),
    Mutant("boolacceptsanything", V, "throw TypeMismatch()", "self = false\n        return", mode="stmt", nth=2),
    Mutant("stringacceptsanything", V, "throw TypeMismatch()", 'self = ""\n        return', mode="stmt", nth=3),
    Mutant("intacceptsanything", V, "throw TypeMismatch()", "self = 0\n        return", mode="stmt", nth=4),
    Mutant("doubleacceptsanything", V, "throw TypeMismatch()", "self = 0", mode="stmt", nth=5),
    Mutant("encodablewritesnull", V, "return try JSONDecoder().decode(FlagValue.self, from: json)", "return .null", mode="stmt"),
    Mutant("flagvalueidentitynull", V, "self = flagValue", "self = .null", mode="stmt"),
    Mutant("boolwrittennull", V, ".bool(self)", ".null"),
    Mutant("stringwrittenempty", V, ".string(self)", '.string("")'),
    Mutant("intwrittenzero", V, ".int(self)", ".int(0)"),
    Mutant("doublewrittenzero", V, ".double(self)", ".double(0)"),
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
    Mutant("nullnotdecoded", E, "container.decodeNil()", "false"),
    Mutant("boolnotdecoded", E, "try? container.decode(Bool.self)", "Bool?.none"),
    Mutant("booldecodednegated", E, "self = .bool(value)", "self = .bool(!value)", mode="stmt"),
    Mutant("intnotdecoded", E, "try? container.decode(Int.self)", "Int?.none"),
    Mutant("intdecodedasdouble", E, "self = .int(value)", "self = .double(Double(value))", mode="stmt"),
    Mutant("doublenotdecoded", E, "try? container.decode(Double.self)", "Double?.none"),
    Mutant("doubledecodedrounded", E, "self = .double(value)", "self = .double(value.rounded())", mode="stmt"),
    Mutant("stringnotdecoded", E, "try? container.decode(String.self)", "String?.none"),
    Mutant("stringdecodedempty", E, "self = .string(value)", 'self = .string("")', mode="stmt"),
    Mutant("listnotdecoded", E, "try? container.decode([FlagValue].self)", "[FlagValue]?.none"),
    Mutant("listdecodedempty", E, "self = .list(values)", "self = .list([])", mode="stmt"),
    Mutant("structurenotdecoded", E, "try? container.decode([String: FlagValue].self)", "[String: FlagValue]?.none"),
    Mutant("structuredecodedempty", E, "self = .structure(values)", "self = .structure([:])", mode="stmt"),
    Mutant("noshapedecodedasnull", E, NO_SHAPE_THROW, "self = .null", mode="stmt"),
    # StaticVendor, FeatureFlag and EvaluationContext
    Mutant("staticanswersnothing", S, "store[key]", "nil"),
    Mutant("staticignoreskey", S, "store[key]", 'store[""]'),
    Mutant("staticnamedropped", S, "self.name = name", 'self.name = ""', mode="stmt"),
    # StaticVendor's updates, which its FlagValueStore makes. A vendor that reports no change
    # leaves a listener waiting, so those mutants are caught by the suites' time limit, a minute each.
    Mutant("staticinitempty", S, "store = FlagValueStore(values)", "store = FlagValueStore()", mode="stmt"),
    Mutant("staticvaluesempty", S, "store.values", "[String: FlagValue]()"),
    Mutant("updatestoresnothing", S, "store.updateValue(value, forKey: key)", "store[key]"),
    Mutant("removekeepsvalue", S, "store.removeValue(forKey: key)", "store[key]"),
    # A store made on the spot is released at once, so its `changes` ends before any update.
    Mutant("staticchangesheardnowhere", S, "store.changes", "FlagValueStore().changes"),
    # FlagValueStore. `$0[key]` is the subscript's read; the update and removal mutants below write
    # more of it, so these two come first.
    Mutant("valuestoreanswersnothing", G, "$0[key]", "nil"),
    Mutant("valuestoreignoreskey", G, "$0[key]", "$0.values.first"),
    Mutant("valuestoreinitempty", G, "storage = Mutex(values)", "storage = Mutex([:])", mode="stmt"),
    Mutant("valuestorevaluesempty", G, "storage.withLock { $0 }", "[String: FlagValue]()"),
    Mutant("valuestoreupdatestoresnothing", G, "$0.updateValue(value, forKey: key)", "$0[key]"),
    Mutant("valuestoreremovekeepsvalue", G, "$0.removeValue(forKey: key)", "$0[key]"),
    Mutant("valuestoreupdatereturnsnil", G, "return previous", "return nil", mode="stmt", nth=0),
    Mutant("valuestoreremovereturnsnil", G, "return previous", "return nil", mode="stmt", nth=1),
    Mutant("valuestoreupdatereportsnothing", G, "changedKeys.send(key)", "_ = key", mode="stmt", nth=0),
    Mutant("valuestoreupdatereportswrongkey", G, "changedKeys.send(key)", 'changedKeys.send("")', mode="stmt", nth=0),
    Mutant("valuestoreremovereportsnothing", G, "changedKeys.send(key)", "_ = key", mode="stmt", nth=1),
    Mutant("valuestorereplacereportsnothing", G, "changedKeys.send(key)", "_ = key", mode="stmt", nth=2),
    Mutant("valuestorechangesheardnowhere", G, "changedKeys.eraseToAnyAsyncSequence()",
           "PassthroughSubject<String>().eraseToAnyAsyncSequence()"),
    Mutant("valuestorechangesneverend", G, "changedKeys.send(completion: .finished)", "_ = changedKeys", mode="stmt"),
    # replaceValues(with:): nth=1 of `return changed` is the method's own, after its lock's.
    Mutant("replacekeepsvalues", G, "values = newValues", "_ = newValues", mode="stmt"),
    Mutant("replacereturnsnothing", G, "return changed", "return []", mode="stmt", nth=1),
    Mutant("replacediffsagainstitself", G, "values.keysDiffering(from: newValues)", "newValues.keysDiffering(from: newValues)"),
    Mutant("replacereportsunchanged", G, "self[$0] != other[$0]", "true"),
    Mutant("replacemissesremoved", G, "Set(keys).union(other.keys)", "Set(other.keys)"),
    Mutant("replacemissesadded", G, "Set(keys).union(other.keys)", "Set(keys)"),
    Mutant("replacereportsdescending", G, "differing.sorted()", "differing.sorted(by: >)"),
    # FlagClient.values(of:in:)
    Mutant("valuesinitialisdefault", C, "Just(evaluation(of: flag, in: context))",
           "Just(FlagEvaluation<Value>(value: flag.defaultValue, reason: .default))"),
    # nth=4 of `evaluation(of: flag, in: context)`, counting the copies the mutants above keep, is
    # the stream's `.map` after a change.
    Mutant("valueschangeignorescontext", C, "evaluation(of: flag, in: context)", "evaluation(of: flag)", nth=4),
    Mutant("valueschangeisdefault", C, "evaluation(of: flag, in: context)",
           "FlagEvaluation(value: flag.defaultValue, reason: .default)", nth=4),
    Mutant("valuesanykey", C, "keys.contains($0)", "true"),
    Mutant("valuesnokey", C, "keys.contains($0)", "false"),
    # The keys a flag's stream listens for: its own, and each guarding breaker's vendor key.
    Mutant("valuesflagkeyonly", C, "Set([flag.key] + flag.guards.compactMap(\\.breaker.vendorKey))", "Set([flag.key])"),
    Mutant("valuesvendorkeysonly", C, "Set([flag.key] + flag.guards.compactMap(\\.breaker.vendorKey))",
           "Set(flag.guards.compactMap(\\.breaker.vendorKey))"),
    Mutant("valuesrepeat", XR, "previous.value == next.value", "false"),
    Mutant("valuesexperimentkind", C, "values(of: flag, as: .flag, in: context)", "values(of: flag, as: .experiment, in: context)"),
    Mutant("valuesneverlisten", C, "$0.changes.makeAsyncIterator()", "[String]().async.eraseToAnyAsyncSequence().makeAsyncIterator()"),
    # nth=24 of `vendors` is the stream's `let vendorChanges = vendors.map`; the mutant before it
    # writes one more `vendors` in front of the original, which nth=25 then is.
    Mutant("valuesfirstvendoronly", C, "vendors", "Array(vendors.prefix(1))", nth=24),
    Mutant("valueslastvendoronly", C, "vendors", "Array(vendors.suffix(1))", nth=25),
    Mutant("valuesmergedropsvendors", C, "vendorChanges + [overrideChanges, lockChanges]", "[overrideChanges, lockChanges]"),
    Mutant("valuesmergedropsstores", C, "vendorChanges + [overrideChanges, lockChanges]", "vendorChanges"),
    # FlagClient's overrides
    Mutant("clientdropsoverrides", C, "self.overrides = overrides", "self.overrides = InMemoryOverrideStore()", mode="stmt"),
    Mutant("overrideignored", C, "overrides.value(forKey: flag.key)", "nil"),
    Mutant("overridewrongkey", C, "overrides.value(forKey: flag.key)", 'overrides.value(forKey: "")'),
    Mutant("overridetypeunchecked", C, "try? Value(flagValue: override)", "flag.defaultValue"),
    Mutant("overridereasonresolved", C, "FlagEvaluation(value: value, reason: .override)",
           "FlagEvaluation(value: value, reason: .resolved(by: \"\"))"),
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
    # FlagClient's locks, each kept under the flag's key and the context's targeting key.
    # `LockKey(flagKey: flag.key, targetingKey: context.targetingKey)` is the evaluation's (nth=0),
    # lock(_:in:)'s (nth=1), then unlock(_:in:)'s (nth=2); no mutant before those writes another.
    # nth=2 of `value(of: flag, in: context)` is lock(_:in:)'s return, after the stream's two.
    # lock(_:in:)'s return ignoring its context would be equivalent: the flag is locked by then,
    # so the vendor isn't asked. The default context is a default argument, which can't be
    # mutated; FlagClientLockTests' "Without a context" test pins it.
    Mutant("clientdropslocks", C, "self.locks = locks", "self.locks = InMemoryLockStore()", mode="stmt"),
    Mutant("lockignored", C, "locks.value(for: LockKey(flagKey: flag.key, targetingKey: context.targetingKey))", "nil"),
    # unlocknothing comes before the mutants inside its statement, which would otherwise hide it.
    Mutant("unlocknothing", C, "locks.removeValue(for: LockKey(flagKey: flag.key, targetingKey: context.targetingKey))",
           "_ = flag", mode="stmt"),
    Mutant("lockwrongkey", C, "LockKey(flagKey: flag.key, targetingKey: context.targetingKey)",
           'LockKey(flagKey: "", targetingKey: context.targetingKey)', nth=0),
    Mutant("lockreadignoressubject", C, "LockKey(flagKey: flag.key, targetingKey: context.targetingKey)",
           "LockKey(flagKey: flag.key)", nth=0),
    Mutant("lockcaptureignoressubject", C, "LockKey(flagKey: flag.key, targetingKey: context.targetingKey)",
           "LockKey(flagKey: flag.key)", nth=1),
    Mutant("unlockignoressubject", C, "LockKey(flagKey: flag.key, targetingKey: context.targetingKey)",
           "LockKey(flagKey: flag.key)", nth=2),
    Mutant("lockreasonresolved", C, "FlagEvaluation(value: value, reason: .locked)",
           "FlagEvaluation(value: value, reason: .resolved(by: \"\"))"),
    Mutant("lockedtypeunchecked", C, "try? Value(flagValue: answer)", "defaultValue"),
    # nth=7 of `defaultValue`, counting those the mutants above write, is the last in the file:
    # FeatureFlag.value(lockedAt:)'s `case .default`.
    Mutant("lockeddefaultskipped", C, "defaultValue", "nil", nth=7),
    Mutant("lockalwaysrecaptures", C, "locks.value(for: key).flatMap(flag.value(lockedAt:)) == nil", "true"),
    Mutant("locknevercaptures", C, "locks.value(for: key).flatMap(flag.value(lockedAt:)) == nil", "false"),
    Mutant("lockstoresnothing", C, "locks.updateValue(lockedValue(of: flag, in: context), for: key)", "_ = flag",
           mode="stmt"),
    Mutant("lockwrongstorekey", C, "locks.updateValue(lockedValue(of: flag, in: context), for: key)",
           'locks.updateValue(lockedValue(of: flag, in: context), for: LockKey(flagKey: ""))', mode="stmt"),
    # lockwrongstorekey writes a copy of the capture above the original, which is nth=1.
    Mutant("lockalwaysdefault", C, "lockedValue(of: flag, in: context)", ".default", nth=1),
    Mutant("lockreturnsdefault", C, "return value(of: flag, in: context)", "return flag.defaultValue", mode="stmt"),
    Mutant("lockcaptureignorescontext", C, "$0.resolve(flag.key, in: context)",
           "$0.resolve(flag.key, in: EvaluationContext())"),
    Mutant("lockcapturewrongkey", C, "$0.resolve(flag.key, in: context)", '$0.resolve("", in: context)'),
    Mutant("lockcaptureignorestype", C, "(try? Value(flagValue: $0)) != nil", "true"),
    Mutant("lockcaptureskipsfirst", C, "vendors.lazy", "Array(vendors.dropFirst()).lazy"),
    # Asks every vendor before looking for the first usable answer.
    Mutant("lockcaptureeager", C, "vendors.lazy",
           "Array(vendors.filter { _ = try? $0.resolve(flag.key, in: context); return true }).lazy"),
    Mutant("lockcapturedropsanswer", C, "return .value(answer)", "return .default", mode="stmt"),
    Mutant("unlockallnothing", C, "locks.removeAll(forTargetingKey: context.targetingKey)", "_ = context", mode="stmt"),
    Mutant("unlockalleveryone", C, "locks.removeAll(forTargetingKey: context.targetingKey)", "locks.removeAll()",
           mode="stmt"),
    Mutant("unlockallanonymous", C, "locks.removeAll(forTargetingKey: context.targetingKey)",
           "locks.removeAll(forTargetingKey: nil)", mode="stmt"),
    Mutant("valuesignorelocks", C, "locks.changes.makeAsyncIterator()",
           "[LockKey]().async.eraseToAnyAsyncSequence().makeAsyncIterator()"),
    Mutant("valuesanysubjectslock", C, "$0.targetingKey == targetingKey", "true"),
    Mutant("valuesanonymouslocksonly", C, "$0.targetingKey == targetingKey", "$0.targetingKey == nil"),
    # FlagClient.prepare(for:)
    Mutant("preparenothing", "FlagClient+Prepare.swift", "await vendor.prepare(for: context)", "_ = vendor", mode="stmt"),
    Mutant("prepareignorescontext", "FlagClient+Prepare.swift", "vendor.prepare(for: context)",
           "vendor.prepare(for: EvaluationContext())"),
    # LockKey
    Mutant("lockkeyflagdropped", "LockKey.swift", "self.flagKey = flagKey", 'self.flagKey = ""', mode="stmt"),
    Mutant("lockkeysubjectdropped", "LockKey.swift", "self.targetingKey = targetingKey", "self.targetingKey = nil",
           mode="stmt"),
    # InMemoryLockStore. Equivalent, so unplanted: dropping removeValue(for:)'s
    # `locks[key.targetingKey] = nil`, which frees an emptied subject's room but changes no answer.
    Mutant("lockstoreinitempty", L, "Dictionary(grouping: locks, by: \\.key.targetingKey)",
           "Dictionary(grouping: [LockKey: LockedValue](), by: \\.key.targetingKey)"),
    Mutant("lockstoreinitonesubject", L, "Dictionary(grouping: locks, by: \\.key.targetingKey)",
           "Dictionary(grouping: locks, by: { _ in String?.none })"),
    Mutant("lockstoreanswersnothing", L, "$0[key.targetingKey]?[key.flagKey]", "nil"),
    Mutant("lockstorereadignoressubject", L, "$0[key.targetingKey]?[key.flagKey]", "$0[nil]?[key.flagKey]"),
    Mutant("lockstoreupdatestoresnothing", L, "storage.withLock { $0[key.targetingKey, default: [:]][key.flagKey] = value }",
           "_ = value", mode="stmt"),
    Mutant("lockstoreupdateignoressubject", L, "$0[key.targetingKey, default: [:]][key.flagKey] = value",
           "$0[nil, default: [:]][key.flagKey] = value", mode="stmt"),
    Mutant("lockstoreremovekeepsvalue", L, "locks[key.targetingKey]?[key.flagKey] = nil", "_ = key", mode="stmt"),
    Mutant("lockstoreremovesubject", L, "locks[key.targetingKey]?[key.flagKey] = nil", "locks[key.targetingKey] = nil",
           mode="stmt"),
    # reportsnone comes first, as the two after it mutate inside its expression.
    Mutant("lockstoreremovesubjectreportsnone", L, "locks.removeValue(forKey: targetingKey).map { $0.keys.sorted() } ?? []",
           "[String]()"),
    Mutant("lockstoreremovesubjectkeeps", L, "locks.removeValue(forKey: targetingKey)", "locks[targetingKey]"),
    Mutant("lockstoreremovesubjectunsorted", L, "$0.keys.sorted()", "$0.keys.sorted(by: >)"),
    Mutant("lockstoreremovesubjectreportsnothing", L,
           "changedKeys.send(LockKey(flagKey: flagKey, targetingKey: targetingKey))", "_ = flagKey", mode="stmt"),
    Mutant("lockstoreremovesubjectreportsanonymous", L, "LockKey(flagKey: flagKey, targetingKey: targetingKey)",
           "LockKey(flagKey: flagKey)"),
    Mutant("lockstoreremoveallkeepsvalues", L, "locks.removeAll()", "_ = locks", mode="stmt"),
    Mutant("lockstoreremoveallreversed", L, "keys.sorted(by: LockKey.precedes)",
           "Array(keys.sorted(by: LockKey.precedes).reversed())"),
    # lockstoreremoveallreversed writes a copy of the sort above the original, which is nth=1.
    Mutant("lockstoreremoveallreportsnone", L, "keys.sorted(by: LockKey.precedes)", "[LockKey]()", nth=1),
    Mutant("lockkeyorderignoressubject", L, "first.targetingKey != second.targetingKey", "false"),
    Mutant("lockkeyorderanonymouslast", L, "return true", "return false", mode="stmt"),
    Mutant("lockkeyordersubjectsdescending", L, "firstSubject < secondSubject", "firstSubject > secondSubject"),
    Mutant("lockstoreupdatereportsnothing", L, "changedKeys.send(key)", "_ = key", mode="stmt", nth=0),
    Mutant("lockstoreupdatereportswrongkey", L, "changedKeys.send(key)", 'changedKeys.send(LockKey(flagKey: ""))',
           mode="stmt", nth=0),
    Mutant("lockstoreremovereportsnothing", L, "changedKeys.send(key)", "_ = key", mode="stmt", nth=1),
    Mutant("lockstoreremoveallreportsnothing", L, "changedKeys.send(key)", "_ = key", mode="stmt", nth=2),
    # Vendor's default changes. A default that never ends leaves the listener of a vendor without
    # changes waiting, so the suite's time limit catches it.
    Mutant("defaultchangesneverend", P, "[String]().async.eraseToAnyAsyncSequence()",
           "AsyncStream<String> { _ in }.eraseToAnyAsyncSequence()"),
    Mutant("defaultnameempty", P, "String(describing: Self.self)", '""'),
    Mutant("flagkeydropped", F, "self.key = key", 'self.key = ""', mode="stmt"),
    Mutant("targetingkeydropped", X, "self.targetingKey = targetingKey", "self.targetingKey = nil", mode="stmt"),
    Mutant("attributesdropped", X, "self.attributes = attributes", "self.attributes = [:]", mode="stmt"),
    # Circuit breakers, after every mutant above, so none of those moves. A mutant whose `new`
    # repeats the next one's `old` leaves the original as the second copy, which that one picks
    # with nth=1. Most live in FlagClient+CircuitBreakers.swift (R).
    Mutant("clientdropsbreakers", C, "self.breakers = breakers", "self.breakers = InMemoryCircuitBreakerStore()",
           mode="stmt"),
    Mutant("breakerignored", C, "offValue(of: flag, in: context)", "nil"),
    Mutant("breakerignorescontext", C, "offValue(of: flag, in: context)", "offValue(of: flag, in: EvaluationContext())"),
    Mutant("breakerreasonoverride", C, "FlagEvaluation(value: offValue, reason: .circuitBreaker)",
           "FlagEvaluation(value: offValue, reason: .override)"),
    Mutant("breakeroffisdefault", C, "FlagEvaluation(value: offValue, reason: .circuitBreaker)",
           "FlagEvaluation(value: flag.defaultValue, reason: .circuitBreaker)"),
    Mutant("valuesignorebreakers", C, "breakers.changes.makeAsyncIterator()",
           "[String]().async.eraseToAnyAsyncSequence().makeAsyncIterator()"),
    Mutant("valuesanybreaker", C, "breakerNames.contains($0)", "true"),
    Mutant("valuesnobreaker", C, "breakerNames.contains($0)", "false"),
    # The off value: the first guard whose breaker isn't reset. breakerlastguardwins writes a copy
    # of the guard's test above the original, so the original is nth=1 from then on, and
    # breakerguardignorescontext writes one more `$0.breaker` before it.
    Mutant("breakerlastguardwins", R, "flag.guards.first { state(of: $0.breaker, in: context) != .reset }?.offValue",
           "flag.guards.last { state(of: $0.breaker, in: context) != .reset }?.offValue"),
    Mutant("breakeranyguard", R, "state(of: $0.breaker, in: context) != .reset", "true", nth=1),
    Mutant("breakerguardignorescontext", R, "state(of: $0.breaker, in: context)", "state(of: $0.breaker)", nth=1),
    Mutant("breakerwrongbreaker", R, "$0.breaker", 'CircuitBreaker("")', nth=2),
    # trip(_:by:) and reset(_:by:). resetnothing comes before tripresets, whose `new` is its `old`.
    Mutant("resetnothing", R, "breakers.reset(breaker, by: source)", "_ = breaker", mode="stmt"),
    Mutant("resetbycode", R, "breakers.reset(breaker, by: source)", "breakers.reset(breaker, by: .code)", mode="stmt"),
    Mutant("tripnothing", R, "breakers.trip(breaker, by: source)", "_ = breaker", mode="stmt"),
    Mutant("tripbycode", R, "breakers.trip(breaker, by: source)", "breakers.trip(breaker, by: .code)", mode="stmt"),
    Mutant("tripresets", R, "breakers.trip(breaker, by: source)", "breakers.reset(breaker, by: source)", mode="stmt"),
    # state(of:in:): the stored sources, with the vendor's added while its flag answers true.
    Mutant("stateignoresstore", R, "breakers.state(of: breaker).sources", "Set<CircuitBreaker.Source>()"),
    Mutant("stateignoresvendor", R, "breaker.isTripped(byFirstAnswerOf: vendors, in: context)", "false"),
    Mutant("statealwaysvendor", R, "breaker.isTripped(byFirstAnswerOf: vendors, in: context)", "true"),
    Mutant("statevendorignorescontext", R, "breaker.isTripped(byFirstAnswerOf: vendors, in: context)",
           "breaker.isTripped(byFirstAnswerOf: vendors, in: EvaluationContext())"),
    Mutant("statevendorreplacesstore", R, "stored.union([.vendor])", "[.vendor]"),
    Mutant("statevendordropped", R, "stored.union([.vendor])", "stored"),
    # The vendor flag: the first Boolean answer of the vendors, in order.
    Mutant("vendorflagwrongkey", R, "FeatureFlag(vendorKey, default: false)", 'FeatureFlag("", default: false)'),
    Mutant("vendorflagignorescontext", R, "vendor.answer(for: killSwitch, in: context)",
           "vendor.answer(for: killSwitch, in: EvaluationContext())"),
    # nth=6 of `vendors`, doc comments and the mutants above included, is the loop's.
    Mutant("vendorflaglastvendorfirst", R, "vendors", "Array(vendors.reversed())", nth=6),
    Mutant("vendorflagnegated", R, "return isOn", "return !isOn", mode="stmt"),
    # `return false` is the guard's for a breaker without a vendor key, then the loop's fallback.
    Mutant("vendorflagwithoutkeytrips", R, "return false", "return true", mode="stmt", nth=0),
    Mutant("vendorflagnoanswertrips", R, "return false", "return true", mode="stmt", nth=1),
    # states(of:in:)
    Mutant("statesneverlisten", R, "breakers.changes.makeAsyncIterator()",
           "[String]().async.eraseToAnyAsyncSequence().makeAsyncIterator()"),
    Mutant("statesanyname", R, "$0 == breaker.name", "true"),
    Mutant("statesnoname", R, "$0 == breaker.name", "false"),
    Mutant("statesignorevendors", R, "(breaker.vendorKey == nil ? [] : vendors)", "[any Vendor]()"),
    Mutant("stateswithoutkeylisten", R, "(breaker.vendorKey == nil ? [] : vendors)", "vendors"),
    Mutant("statesfirstvendoronly", R, "(breaker.vendorKey == nil ? [] : vendors)",
           "(breaker.vendorKey == nil ? [] : Array(vendors.prefix(1)))"),
    Mutant("statesanyvendorkey", R, "$0 == breaker.vendorKey", "true"),
    Mutant("statesnovendorkey", R, "$0 == breaker.vendorKey", "false"),
    Mutant("statesmergedropsvendors", R, "[nameChanges.eraseToAnyAsyncSequence()] + vendorKeyChanges",
           "[nameChanges.eraseToAnyAsyncSequence()]"),
    Mutant("statesmergedropsname", R, "[nameChanges.eraseToAnyAsyncSequence()] + vendorKeyChanges", "vendorKeyChanges"),
    Mutant("statesinitialreset", R, "Just(state(of: breaker, in: context))", "Just(CircuitBreaker.State.reset)"),
    Mutant("statesinitialignorescontext", R, "Just(state(of: breaker, in: context))", "Just(state(of: breaker))"),
    Mutant("stateschangeisreset", R, "changes.map { _ in state(of: breaker, in: context) }",
           "changes.map { _ in CircuitBreaker.State.reset }"),
    Mutant("stateschangeignorescontext", R, "changes.map { _ in state(of: breaker, in: context) }",
           "changes.map { _ in state(of: breaker) }"),
    Mutant("statesrepeat", R, "previousState == nextState", "false"),
    # monitor(_:every:clock:healthCheck:). A mutant that stops a check from coming leaves the test
    # waiting for it, so the suite's time limit catches it. The first check's `await check` comes
    # before the loop's.
    Mutant("monitorallowszero", R, "interval > .zero", "interval >= .zero"),
    Mutant("monitorrefusesall", R, "interval > .zero", "false"),
    Mutant("monitornofirstcheck", R, "await check(breaker, with: healthCheck)", "_ = healthCheck", mode="stmt", nth=0),
    Mutant("monitornolatercheck", R, "await check(breaker, with: healthCheck)", "_ = healthCheck", mode="stmt", nth=1),
    Mutant("monitorlongerinterval", R, "clock.sleep(for: interval)", "clock.sleep(for: interval * 2)"),
    Mutant("monitorshorterinterval", R, "clock.sleep(for: interval)", "clock.sleep(for: interval / 2)"),
    # A sleep that throws keeps the loop going rather than ending it: once cancelled, the
    # monitoring spins through checks and never returns, which the suite's time limit catches.
    Mutant("monitorcancelledsleepcontinues", R,
           "// A clock's sleep throws when the task is cancelled, which ends the monitoring.\n                return",
           "continue", mode="stmt"),
    Mutant("checkresetsnothing", R, "breakers.reset(breaker, by: .healthCheck)", "_ = breaker", mode="stmt"),
    Mutant("checkresetsbycode", R, "breakers.reset(breaker, by: .healthCheck)", "breakers.reset(breaker, by: .code)",
           mode="stmt"),
    Mutant("checktripsnothing", R, "breakers.trip(breaker, by: .healthCheck)", "_ = breaker", mode="stmt"),
    Mutant("checktripsbycode", R, "breakers.trip(breaker, by: .healthCheck)", "breakers.trip(breaker, by: .code)",
           mode="stmt"),
    Mutant("checkcancelledtrips", R, "!Task.isCancelled", "true"),
    Mutant("checknevertrips", R, "!Task.isCancelled", "false"),
    # FeatureFlag's guards
    Mutant("guardeddropsbreaker", F, "guards + [Guard(breaker: breaker, offValue: offValue)]", "guards"),
    Mutant("guardedreplacesguards", F, "guards + [Guard(breaker: breaker, offValue: offValue)]",
           "[Guard(breaker: breaker, offValue: offValue)]"),
    Mutant("guardedprepends", F, "guards + [Guard(breaker: breaker, offValue: offValue)]",
           "[Guard(breaker: breaker, offValue: offValue)] + guards"),
    Mutant("flagguardsdropped", F, "self.guards = guards", "self.guards = []", mode="stmt"),
    # CircuitBreaker and its State
    Mutant("breakernamedropped", K, "self.name = name", 'self.name = ""', mode="stmt"),
    Mutant("breakervendorkeydropped", K, "self.vendorKey = vendorKey", "self.vendorKey = nil", mode="stmt"),
    Mutant("statenevertripped", K, "sources.isEmpty ? .reset : .tripped(sources)", "CircuitBreaker.State.reset"),
    Mutant("statealwaystripped", K, "sources.isEmpty ? .reset : .tripped(sources)", ".tripped(sources)"),
    # State.sources: the empty set for reset, else the set it was tripped with.
    Mutant("statesourcesresetcode", K, "return []", "return [.code]", mode="stmt"),
    Mutant("statesourcestrippednone", K, "return sources", "return []", mode="stmt"),
    # InMemoryCircuitBreakerStore. As with the other stores, a store that reports no change leaves
    # a listener waiting, so those mutants are caught by the suites' time limit. Each of trip and
    # reset reports in an `if changed` of its own: nth=0 is trip's, nth=1 reset's. The always-reports
    # mutants write a copy of `changedNames.send(breaker.name)` above each original, so the
    # originals are nth=1 (trip's) and nth=3 (reset's).
    Mutant("breakerstoreinitempty", B,
           "storage = Mutex(Dictionary(tripped.map { ($0.name, [.code]) }, uniquingKeysWith: { first, _ in first }))",
           "storage = Mutex([:])", mode="stmt"),
    Mutant("breakerstoreinitbyoverride", B, "($0.name, [.code])", "($0.name, Set<CircuitBreaker.Source>([.override]))"),
    Mutant("breakerstoreinitnameless", B, "($0.name, [.code])", '("", [.code])'),
    Mutant("breakerstorealwaysreset", B, "storage.withLock { $0[breaker.name] ?? [] }", "Set<CircuitBreaker.Source>()"),
    Mutant("breakerstorereadswrongname", B, "$0[breaker.name] ?? []", '$0[""] ?? []'),
    Mutant("breakerstoretripnothing", B, "$0[breaker.name, default: []].insert(source).inserted", "false"),
    Mutant("breakerstoretripbycode", B, "$0[breaker.name, default: []].insert(source).inserted",
           "$0[breaker.name, default: []].insert(.code).inserted"),
    Mutant("breakerstoreresetnothing", B, "$0[breaker.name]?.remove(source) != nil", "false"),
    Mutant("breakerstoreresetall", B, "$0[breaker.name]?.remove(source) != nil",
           "$0.removeValue(forKey: breaker.name) != nil"),
    Mutant("breakerstoretripalwaysreports", B, "if changed {\n            changedNames.send(breaker.name)\n        }",
           "changedNames.send(breaker.name)", mode="stmt", nth=0),
    Mutant("breakerstoreresetalwaysreports", B, "if changed {\n            changedNames.send(breaker.name)\n        }",
           "changedNames.send(breaker.name)", mode="stmt", nth=1),
    Mutant("breakerstoretripreportsnothing", B, "changedNames.send(breaker.name)", "_ = breaker", mode="stmt", nth=1),
    Mutant("breakerstoretripreportswrongname", B, "changedNames.send(breaker.name)", 'changedNames.send("")',
           mode="stmt", nth=1),
    Mutant("breakerstoreresetreportsnothing", B, "changedNames.send(breaker.name)", "_ = breaker", mode="stmt", nth=3),
    Mutant("breakerstoreresetreportswrongname", B, "changedNames.send(breaker.name)", 'changedNames.send("")',
           mode="stmt", nth=3),
    # Experiment and FlagClient's experiment methods
    Mutant("experimentkeydropped", "Experiment.swift", "FeatureFlag(key, default: control)", 'FeatureFlag("", default: control)'),
    Mutant("experimentkeyempty", "Experiment.swift", "flag.key", '""'),
    Mutant("experimentunguarded", "Experiment.swift", "Experiment(flag: flag.guarded(by: breaker, whenTripped: control))", "self"),
    Mutant("assignmentwrongkey", "FlagClient+Experiment.swift", "experiment.key", '""'),
    Mutant("assignmentignorescontext", "FlagClient+Experiment.swift", "evaluation(of: experiment.flag, in: context)",
           "evaluation(of: experiment.flag)"),
    Mutant("variantignorescontext", "FlagClient+Experiment.swift", "assignment(of: experiment, in: context).value",
           "assignment(of: experiment).value"),
    Mutant("variantsignorecontext", "FlagClient+Experiment.swift", "values(of: experiment.flag, as: .experiment, in: context)",
           "values(of: experiment.flag, as: .experiment, in: EvaluationContext())"),
    # Experiment exposures. variantsignorecontext above copies variants' `.experiment` into its
    # mutant, so nth=0 is assignment's and nth=2 is variants' own.
    Mutant("assignmentflagkind", "FlagClient+Experiment.swift", ".experiment", ".flag", nth=0),
    Mutant("variantsflagkind", "FlagClient+Experiment.swift", ".experiment", ".flag", nth=2),
    # Exposures: what FlagClient reports (FlagClient+Exposures.swift) and how (Exposure.swift).
    Mutant("reportnothing", XR, "reporter?.report(Exposure(key: key, evaluation: evaluation, kind: kind, context: context))",
           "_ = key", mode="stmt"),
    Mutant("reportwrongkey", XR, "reporter?.report(Exposure(key: key, evaluation: evaluation, kind: kind, context: context))",
           'reporter?.report(Exposure(key: "", evaluation: evaluation, kind: kind, context: context))', mode="stmt"),
    Mutant("reportflagkind", XR, "reporter?.report(Exposure(key: key, evaluation: evaluation, kind: kind, context: context))",
           "reporter?.report(Exposure(key: key, evaluation: evaluation, kind: .flag, context: context))", mode="stmt"),
    Mutant("reportexperimentkind", XR, "reporter?.report(Exposure(key: key, evaluation: evaluation, kind: kind, context: context))",
           "reporter?.report(Exposure(key: key, evaluation: evaluation, kind: .experiment, context: context))", mode="stmt"),
    Mutant("reportignorescontext", XR, "reporter?.report(Exposure(key: key, evaluation: evaluation, kind: kind, context: context))",
           "reporter?.report(Exposure(key: key, evaluation: evaluation, kind: kind, context: EvaluationContext()))", mode="stmt"),
    Mutant("valuesnotreported", XR, "_ = reported(evaluation, of: flag.key, as: kind, in: context)", "_ = evaluation"),
    # A report made before removeDuplicates, of each evaluation it compares, so a change that
    # leaves the value as it was reports an exposure though it emits nothing. Made inside the
    # predicate: a mutant changes one site, and the operators in the other order are another type,
    # which a mutant switch can't choose between.
    Mutant("valuesreportbeforededupe", XR, "previous.value == next.value",
           "previous.value == reported(next, of: flag.key, as: kind, in: context).value"),
    Mutant("exposurevaluenull", XE, "(try? evaluation.value.flagValue) ?? .null", ".null"),
    Mutant("exposurenotargetingkey", XE, "context.targetingKey", "nil"),
    # The reason and code maps, from the last case up, so each replacement lands after the cases
    # still to come and leaves their nth unchanged.
    Mutant("exposureerrorisdefault", XE, ".error(code.ofFlagValue)", ".default"),
    Mutant("exposuredefaultisoverride", XE, ".default", ".override", nth=1),
    Mutant("exposurevendordropped", XE, ".resolved(by: vendor)", '.resolved(by: "")'),
    Mutant("exposurelockedisdefault", XE, ".locked", ".default", nth=1),
    Mutant("exposureoverrideisdefault", XE, ".override", ".default", nth=1),
    Mutant("exposurebreakerisdefault", XE, ".circuitBreaker", ".default", nth=1),
    Mutant("exposuremismatchisfailure", XE, ".typeMismatch", ".vendorNotReady", nth=1),
    Mutant("exposurefailureisnotready", XE, ".vendorFailure", ".vendorNotReady", nth=1),
    Mutant("exposurenotreadyisfailure", XE, ".vendorNotReady", ".vendorFailure", nth=1),
    # Merge, which interleaves a stream's sources. mergeneverends comes before
    # mergeswallowserror, whose copy of `continuation.finish()` would otherwise make the original
    # nth=1. A mutant that leaves a base read, or the stream open, makes the tests wait for an end
    # that never comes, so mergeneverends, mergeneverstarts and mergenevercancels are caught by the
    # suites' time limit, a minute each. On WASI, where TimeLimitOnWASI turns the limit off, those
    # tests would hang instead; `just mutate` doesn't run there.
    Mutant("mergedropselements", M, "continuation.yield(element)", "_ = element", mode="stmt"),
    Mutant("mergeneverends", M, "continuation.finish()", "_ = continuation", mode="stmt"),
    Mutant("mergeswallowserror", M, "continuation.finish(throwing: error)", "continuation.finish()", mode="stmt"),
    Mutant("mergeerrornotfinished", M, "continuation.finish(throwing: error)", "_ = error", mode="stmt"),
    Mutant("mergenevercancels", M, "continuation.onTermination = { _ in reading.cancel() }", "_ = reading", mode="stmt"),
    Mutant("mergeneverstarts", M, "try? handlerSet.send()", "_ = handlerSet", mode="stmt"),
]
