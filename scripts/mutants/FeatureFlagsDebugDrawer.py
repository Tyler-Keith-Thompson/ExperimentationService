# Planted bugs for FeatureFlagsDebugDrawer; run with `just mutate FeatureFlagsDebugDrawer`. See scripts/mutate.py.
#
# Each mutant is Mutant(name, file, old, new), where `old` occurs once in
# Sources/FeatureFlagsDebugDrawer/<file> (or `nth=` picks one), and mode="stmt" replaces whole
# statements rather than an expression. Every mutant must be caught; one that survives needs a
# test, or a note here saying why it is equivalent to the original.
#
# The sources sit under `#if canImport(SwiftUI)`, which the Mac compiles, so the Mac tests catch
# these. Not planted: the colors and button styles a row draws (only a person reading the snapshot
# judges them), the list's `.onAppear`, a modifier no expression or statement mutant can drop
# (readsOnAppear pins it), and the notices logged for a record of the plugins' kinds holding another
# type: tests don't pin logs (AGENTS.md), so dropping one would survive. entrymismatchtraps and
# breakermismatchtraps pin that such a record is skipped rather than trapped on.
#
# Known equivalent mutants (they survive by design): none.

TESTS = ["FeatureFlagsDebugDrawerTests"]

P = "FlagClientProvider.swift"
E = "FlagClientProvider+Entry.swift"
B = "CircuitBreakersPlugin.swift"
V = "CircuitBreakersView.swift"
K = "LinkerSetKind+FeatureFlagsDebugDrawer.swift"

MUTANTS = [
    # FlagClientProvider
    Mutant("duplicatekeysallowed", P, "Set(entries.map(\\.key)).count == entries.count", "true"),
    Mutant("livewithoverrides", P, "FlagClient(vendors: client.vendors, locks: client.locks, breakers: client.breakers)", "client"),
    Mutant("liveignoresbreakers", P, "FlagClient(vendors: client.vendors, locks: client.locks, breakers: client.breakers)",
           "FlagClient(vendors: client.vendors, locks: client.locks)"),
    Mutant("liveignoreslocks", P, "FlagClient(vendors: client.vendors, locks: client.locks, breakers: client.breakers)",
           "FlagClient(vendors: client.vendors, breakers: client.breakers)"),
    Mutant("livewithoutcontext", P, "entry.evaluate(live, context).value", "entry.evaluate(live, EvaluationContext()).value"),
    Mutant("reasonfromlive", P, "entry.evaluate(client, context).reason", "entry.evaluate(live, context).reason"),
    Mutant("titledropped", P, "entry.title", "nil"),
    Mutant("currentvaluenil", P, "entry(forKey: key)?.evaluate(client, context).value", "nil"),
    Mutant("currentvaluewithoutcontext", P, "entry(forKey: key)?.evaluate(client, context).value",
           "entry(forKey: key)?.evaluate(client, EvaluationContext()).value"),
    Mutant("overridedropped", P, "try? entry(forKey: key)?.override(client, value)", "_ = value", mode="stmt"),
    Mutant("cleardropped", P, "entry(forKey: key)?.removeOverride(client)", "_ = key", mode="stmt"),
    Mutant("wrongentry", P, "$0.key == key", "$0.key != key"),
    # FlagClientProvider without a list: every registered entry, in display order, for the context.
    # Reading the wrong kind is entrykindchanged, below.
    Mutant("registeredignored", P, "try self.init(client: client, entries: Entry.registered, context: context)",
           "try self.init(client: client, entries: [], context: context)", mode="stmt"),
    Mutant("registeredwithoutcontext", P, "try self.init(client: client, entries: Entry.registered, context: context)",
           "try self.init(client: client, entries: Entry.registered, context: EvaluationContext())", mode="stmt"),
    Mutant("registeredunsorted", P, "inDisplayOrder(LinkerSet<Self>(kind: .flagClientProviderEntries).records.compactMap(registeredEntry))",
           "LinkerSet<Self>(kind: .flagClientProviderEntries).records.compactMap(registeredEntry)"),
    # A record of the kind holding another type is left out, not trapped on.
    Mutant("entrymismatchtraps", P,
           'logger.notice("A record of kind \\"esfl\\" holds another type than FlagClientProvider.Entry, so the drawer leaves it out")',
           'fatalError("mismatch")', mode="stmt"),
    # FlagClientProvider.changes: every source of the client is heard, only a change to the rows
    # yields, the stream finishes with its sources, and cancelling its iteration stops the listening.
    Mutant("changesignorevendors", P, "client.vendors.map { AsyncIteratorSequence($0.changes.makeAsyncIterator()).changeSignals }",
           "[AnyAsyncSequence<Void>]()"),
    Mutant("changesignoreoverrides", P, "AsyncIteratorSequence(client.overrides.changes.makeAsyncIterator()).changeSignals",
           "[Void]().async.eraseToAnyAsyncSequence()"),
    Mutant("changesignorelocks", P, "AsyncIteratorSequence(client.locks.changes.makeAsyncIterator()).changeSignals",
           "[Void]().async.eraseToAnyAsyncSequence()"),
    Mutant("changesignorebreakers", P, "AsyncIteratorSequence(client.breakers.changes.makeAsyncIterator()).changeSignals",
           "[Void]().async.eraseToAnyAsyncSequence()"),
    Mutant("changesrepeat", P, "now != shown", "true"),
    Mutant("changesseedempty", P, "shownAtRead", "[Row]()", nth=1),
    Mutant("changessignalnever", P, "signal.yield()", "_ = signal", mode="stmt"),
    Mutant("changesnoyield", P, "continuation.yield()", "_ = continuation", mode="stmt"),
    Mutant("changesneverfinish", P, "continuation.finish()", "_ = continuation", mode="stmt"),
    Mutant("changesnevermergefinish", P, "signal.finish()", "_ = signal", mode="stmt"),
    Mutant("changesneverstopmerging", P, "merging.cancel()", "_ = merging", mode="stmt"),
    Mutant("rowsignorecurrentvalue", P, "Row(flag: flag, currentValue: entry.evaluate(client, context).value)",
           "Row(flag: flag, currentValue: .bool(false))"),
    # FlagClientProvider.Entry
    Mutant("keychanged", E, "key = flag.key", 'key = flag.key + "-"', mode="stmt"),
    Mutant("entrytitledropped", E, "self.title = title", "self.title = nil", mode="stmt"),
    Mutant("entrydetaildropped", E, "self.detail = detail", "self.detail = nil", mode="stmt"),
    Mutant("variantsdropped", E, "self.variants = variants", "self.variants = []", mode="stmt"),
    Mutant("evaluatewithoutcontext", E, "client.evaluation(of: flag, in: context)", "client.evaluation(of: flag)"),
    Mutant("overridenotset", E, "try client.setOverride(flagValue, for: flag)", "_ = flagValue", mode="stmt"),
    Mutant("removeall", E, "client.removeOverride(for: flag)", "client.removeAllOverrides()", mode="stmt"),
    Mutant("intshownoff", E, ".number(Double($0))", ".number(Double($0) + 1)"),
    # nth counts from 0 in the text as the mutants before rewrote it, so a mutant of a later
    # occurrence comes first.
    Mutant("caseexperimentshownoff", E, ".string($0.rawValue)", '.string("")', nth=2),
    Mutant("experimentshownoff", E, ".string($0.rawValue)", '.string("")', nth=1),
    Mutant("rawshownoff", E, ".string($0.rawValue)", '.string("")', nth=0),
    Mutant("casesunlisted", E, "Variant.allCases.map(\\.rawValue)", "[]"),
    Mutant("variantsneverlisted", E, 'variants.isEmpty ? nil : "Variants: \\(variants.joined(separator: ", "))"', "nil"),
    Mutant("detailseparator", E, 'return [detail, "Reason: \\(reason)", variantsLine].compactMap(\\.self).joined(separator: "\\n")',
           'return [detail, "Reason: \\(reason)", variantsLine].compactMap(\\.self).joined(separator: " ")', mode="stmt"),
    # The separator mutant above holds this old text first; the original is the second occurrence.
    Mutant("detailorder", E, '[detail, "Reason: \\(reason)", variantsLine]', '["Reason: \\(reason)", detail, variantsLine]', nth=1),
    Mutant("boolinverted", E, "return .bool(isOn)", "return .bool(!isOn)", mode="stmt"),
    Mutant("fractionrounded", E, "Int(exactly: number)", "Int(exactly: number.rounded())"),
    Mutant("wholeasdouble", E, "return .int(whole)", "return .double(Double(whole))", mode="stmt"),
    Mutant("numberaswhole", E, "return .double(number)", "return .int(Int(number))", mode="stmt"),
    Mutant("textchanged", E, "return .string(text)", "return .string(text.uppercased())", mode="stmt"),
    # Registered entries' order: the name the drawer shows, ignoring case, then the key.
    Mutant("orderreversed", E, "($0.displayName.lowercased(), $0.key) < ($1.displayName.lowercased(), $1.key)",
           "($0.displayName.lowercased(), $0.key) > ($1.displayName.lowercased(), $1.key)"),
    Mutant("ordercasesensitive", E, "($0.displayName.lowercased(), $0.key) < ($1.displayName.lowercased(), $1.key)",
           "($0.displayName, $0.key) < ($1.displayName, $1.key)"),
    Mutant("orderbykey", E, "($0.displayName.lowercased(), $0.key) < ($1.displayName.lowercased(), $1.key)", "$0.key < $1.key"),
    Mutant("ordertiesreversed", E, "($0.displayName.lowercased(), $0.key) < ($1.displayName.lowercased(), $1.key)",
           "($0.displayName.lowercased(), $1.key) < ($1.displayName.lowercased(), $0.key)"),
    Mutant("displaynamekey", E, "title ?? key", "key"),
    Mutant("reasonbreaker", E, '"a circuit breaker is tripped"', '"tripped"'),
    Mutant("reasonoverride", E, '"overridden"', '"override"'),
    Mutant("reasonlocked", E, '"locked while its feature runs"', '"locked"'),
    Mutant("reasonresolved", E, '"resolved by \\(vendor)"', '"resolved"'),
    Mutant("reasondefault", E, '"no vendor answered, so the default"', '"default"'),
    Mutant("reasonvendornotready", E, '"a vendor hadn\'t loaded yet, so the default"', '"default"'),
    Mutant("reasonvendorfailure", E, '"a vendor failed, so the default"', '"default"'),
    Mutant("reasontypemismatch", E, '"a vendor answered with another type, so the default"', '"default"'),
    # CircuitBreakersPlugin. Names are compared, so two breakers with one name and different vendor
    # keys are duplicates.
    Mutant("duplicatenamesallowed", B, "Set(breakers.map(\\.name)).count == breakers.count", "true"),
    Mutant("duplicatebywholevalue", B, "breakers.map(\\.name)", 'breakers.map { "\\($0)" }'),
    Mutant("breakersdropped", B, "self.breakers = breakers", "self.breakers = []", mode="stmt"),
    Mutant("pluginstatereset", B, "client.state(of: $0)", "CircuitBreaker.State.reset"),
    # The plugin trips and resets by an override. pluginresettrips writes a second
    # `client.trip($0, by: .override)` after the original, so the original stays nth=0; then
    # plugintripresets writes a `client.reset($0, by: .override)` before reset's original, nth=1.
    Mutant("pluginresettrips", B, "client.reset($0, by: .override)", "client.trip($0, by: .override)"),
    Mutant("plugintripresets", B, "client.trip($0, by: .override)", "client.reset($0, by: .override)", nth=0),
    Mutant("plugintripbycode", B, "client.trip($0, by: .override)", "client.trip($0)", nth=0),
    Mutant("pluginresetbycode", B, "client.reset($0, by: .override)", "client.reset($0)", nth=1),
    Mutant("actiontrips", B, "client.reset(breaker, by: .override)", "client.trip(breaker, by: .override)", mode="stmt"),
    Mutant("actionresetsbycode", B, "client.reset(breaker, by: .override)", "client.reset(breaker)", mode="stmt"),
    # The action's "override" keyword: nth=0 is the doc comment's.
    Mutant("actionkeywordoverridedropped", B, '"override"', '"breakers"', nth=1),
    # CircuitBreakersPlugin without a list: every registered breaker, by name.
    # Reading the wrong kind is breakerkindchanged, below.
    Mutant("registeredbreakersignored", B, "CircuitBreaker.registered", "[]"),
    Mutant("registeredbreakersunsorted", B, "LinkerSet<Self>(kind: .circuitBreakers).records.compactMap(registeredBreaker).sorted { $0.name < $1.name }",
           "LinkerSet<Self>(kind: .circuitBreakers).records.compactMap(registeredBreaker)"),
    # A record of the kind holding another type is left out, not trapped on.
    Mutant("breakermismatchtraps", B,
           'logger.notice("A record of kind \\"escb\\" holds another type than CircuitBreaker, so the drawer leaves it out")',
           'fatalError("mismatch")', mode="stmt"),
    Mutant("registeredbreakersreversed", B, "$0.name < $1.name", "$0.name > $1.name"),
    # The kinds apps write in `@LinkerSetEntry(kind:)`.
    Mutant("entrykindchanged", K, "0x6573_666C", "0x6573_666D"),
    Mutant("breakerkindchanged", K, "0x6573_6362", "0x6573_6363"),
    # CircuitBreakersView
    Mutant("refreshreadsnothing", V, "states = breakers.map(state)", "states = []", mode="stmt"),
    Mutant("initialstatesempty", V, "breakers.map(state)", "[]", nth=0),
    # The button follows the override, the source it trips and resets. Later occurrences first, as
    # above.
    Mutant("labelinverted", V, "row.isOverridden", "!row.isOverridden", nth=3),
    Mutant("buttontitleinverted", V, "row.isOverridden", "!row.isOverridden", nth=1),
    Mutant("toggleinverted", V, "row.isOverridden", "!row.isOverridden", nth=0),
    Mutant("resetallnotrefreshed", V, "refresh()", "_ = breakers", mode="stmt", nth=1),
    Mutant("rownotrefreshed", V, "refresh()", "_ = row", mode="stmt", nth=0),
    Mutant("resetallresetsnothing", V, "breakers.forEach(onReset)", "_ = onReset", mode="stmt"),
    Mutant("resetallalwaysenabled", V, "!states.contains { $0.sources.contains(.override) }", "false"),
    Mutant("resetallanytrip", V, "$0.sources.contains(.override)", "!$0.sources.isEmpty"),
    Mutant("refreshbuttoninert", V, 'Button("Refresh", action: refresh)', 'Button("Refresh", action: {})'),
    Mutant("emptylistshowsrows", V, "rows.isEmpty ? .noBreakers : .breakers(rows)", ".breakers(rows)"),
    Mutant("rowsourcesdropped", V, "Row(breaker: $0, sources: $1.sources)", "Row(breaker: $0, sources: [])"),
    # The buttons' labels say they act by an override.
    Mutant("triplabelplain", V, '"Trip \\(row.breaker.name) by override"', '"Trip \\(row.breaker.name)"'),
    Mutant("resetlabelplain", V, '"Remove the override on \\(row.breaker.name)"', '"Reset \\(row.breaker.name)"'),
    # Reset's hint names the other sources that keep the breaker tripped, and only Reset has one.
    Mutant("hintdropped", V, "row.toggleHint", '""'),
    Mutant("hintnamesoverride", V, "sources.subtracting([.override])", "sources"),
    Mutant("hintontrip", V, "isOverridden && !others.isEmpty", "!others.isEmpty"),
    Mutant("hintwithoutothers", V, "isOverridden && !others.isEmpty", "isOverridden"),
    # A row's status: what tripped the breaker, in the order the sources are declared.
    Mutant("istrippedalways", V, "!sources.isEmpty", "true"),
    # Reset All's `$0.sources.contains(.override)` comes first.
    Mutant("isoverriddenalways", V, "sources.contains(.override)", "true", nth=1),
    Mutant("sourcesreversed", V, "CircuitBreaker.Source.allCases.filter(sources.contains)",
           "CircuitBreaker.Source.allCases.reversed().filter(sources.contains)"),
    Mutant("sourcesall", V, "CircuitBreaker.Source.allCases.filter(sources.contains)",
           "CircuitBreaker.Source.allCases.filter { _ in true }"),
    Mutant("sourcesjoinedbyor", V, 'names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))',
           'names.formatted(.list(type: .or).locale(Locale(identifier: "en_US")))'),
    # The list is English whatever the device's locale. Dropping the locale outright is equivalent
    # where the tests run in English, so this mutant stands for a device in another language. The
    # mutant above leaves the original as the second copy.
    Mutant("listlocalegerman", V, 'Locale(identifier: "en_US")', 'Locale(identifier: "de_DE")', nth=1),
    Mutant("resettextchanged", V, '"Reset: its flags resolve as usual"', '"Reset"'),
    Mutant("codenamechanged", V, '"app code"', '"code"'),
    Mutant("overridenamechanged", V, '"an override"', '"override"'),
    Mutant("vendornamechanged", V, '"its vendor flag"', '"vendor"'),
    Mutant("healthchecknamechanged", V, '"its health check"', '"health check"'),
]
