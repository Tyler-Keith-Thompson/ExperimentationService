# Planted bugs for FeatureFlagsDebugDrawer; run with `just mutate FeatureFlagsDebugDrawer`. See scripts/mutate.py.
#
# Each mutant is Mutant(name, file, old, new), where `old` occurs once in
# Sources/FeatureFlagsDebugDrawer/<file> (or `nth=` picks one), and mode="stmt" replaces whole
# statements rather than an expression. Every mutant must be caught; one that survives needs a
# test, or a note here saying why it is equivalent to the original.
#
# The sources sit under `#if canImport(SwiftUI)`, which the Mac compiles, so the Mac tests catch
# these. Not planted: the colors and button styles a row draws (only a person reading the snapshot
# judges them) and the list's `.onAppear`, a modifier no expression or statement mutant can drop
# (readsOnAppear pins it).
#
# Known equivalent mutants (they survive by design): none.

TESTS = ["FeatureFlagsDebugDrawerTests"]

P = "FlagClientProvider.swift"
E = "FlagClientProvider+Entry.swift"
B = "CircuitBreakersPlugin.swift"
V = "CircuitBreakersView.swift"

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
    Mutant("reasonbreaker", E, '"a circuit breaker is tripped"', '"tripped"'),
    Mutant("reasonoverride", E, '"overridden"', '"override"'),
    Mutant("reasonlocked", E, '"locked while its feature runs"', '"locked"'),
    Mutant("reasonresolved", E, '"resolved by \\(vendor)"', '"resolved"'),
    Mutant("reasondefault", E, '"no vendor answered, so the default"', '"default"'),
    Mutant("reasonvendornotready", E, '"a vendor hadn\'t loaded yet, so the default"', '"default"'),
    Mutant("reasonvendorfailure", E, '"a vendor failed, so the default"', '"default"'),
    Mutant("reasontypemismatch", E, '"a vendor answered with another type, so the default"', '"default"'),
    # CircuitBreakersPlugin
    Mutant("duplicatenamesallowed", B, "Set(breakers).count == breakers.count", "true"),
    Mutant("breakersdropped", B, "self.breakers = breakers", "self.breakers = []", mode="stmt"),
    Mutant("pluginstatereset", B, "client.state(of: $0)", "CircuitBreaker.State.reset"),
    # The second's old text is in the first's new text too; onTrip comes before onReset, so the
    # original is the first occurrence.
    Mutant("pluginresettrips", B, "client.reset($0)", "client.trip($0)"),
    Mutant("plugintripresets", B, "client.trip($0)", "client.reset($0)", nth=0),
    Mutant("actiontrips", B, "client.reset(breaker)", "client.trip(breaker)", mode="stmt"),
    # CircuitBreakersView
    Mutant("refreshreadsnothing", V, "states = breakers.map(state)", "states = []", mode="stmt"),
    Mutant("initialstatesempty", V, "breakers.map(state)", "[]", nth=0),
    # Later occurrences first, as above.
    Mutant("labelinverted", V, "row.isTripped", "!row.isTripped", nth=5),
    Mutant("buttontitleinverted", V, "row.isTripped", "!row.isTripped", nth=3),
    Mutant("statetextinverted", V, "row.isTripped", "!row.isTripped", nth=1),
    Mutant("toggleinverted", V, "row.isTripped", "!row.isTripped", nth=0),
    Mutant("resetallnotrefreshed", V, "refresh()", "_ = breakers", mode="stmt", nth=1),
    Mutant("rownotrefreshed", V, "refresh()", "_ = row", mode="stmt", nth=0),
    Mutant("resetallresetsnothing", V, "breakers.forEach(onReset)", "_ = onReset", mode="stmt"),
    Mutant("resetallalwaysenabled", V, "!states.contains(.tripped)", "false"),
    Mutant("refreshbuttoninert", V, 'Button("Refresh", action: refresh)', 'Button("Refresh", action: {})'),
    Mutant("emptylistshowsrows", V, "rows.isEmpty ? .noBreakers : .breakers(rows)", ".breakers(rows)"),
    Mutant("trippedisreset", V, "$1 == .tripped", "$1 == .reset"),
]
