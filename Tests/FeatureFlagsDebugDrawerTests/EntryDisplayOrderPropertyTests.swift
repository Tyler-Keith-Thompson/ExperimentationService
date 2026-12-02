// The tests run on the Mac; Linux builds this target empty, without DebugDrawer.
// Property tests against a naive reference: registered entries are listed by what the drawer shows.
#if os(macOS)
import ExperimentationServiceTestSupport
import FeatureFlags
import PropertyBased
import Testing
@testable import FeatureFlagsDebugDrawer

@Suite("FlagClientProvider.Entry: display order", .timeLimit(.minutes(1)))
struct EntryDisplayOrderPropertyTests {
    @Test("Entries are ordered by title, or key without one, ignoring case, then by key", .tags(.randomized))
    func matchesReference() async {
        let key = Gen.element(of: ["a", "b", "c", "d"]).map { $0! }
        let title = Gen.element(of: [nil, "A", "a", "B", "b", "C", "Zed"]).map { $0 ?? nil }
        let entries = zip(key, title).array(of: 0 ... 6)
        await propertyCheck(count: 500, input: entries) { entries in
            let unordered = entries.map { key, title in
                FlagClientProvider.Entry.flag(FeatureFlags.FeatureFlag(key, default: false), title: title)
            }
            // Naive: group by the lowercased name the drawer shows, take the groups in name order,
            // and each group's keys in order.
            let groups = Dictionary(grouping: entries) { key, title in (title ?? key).lowercased() }
            let expected = groups.keys.sorted().flatMap { name in groups[name, default: []].map(\.0).sorted() }

            let actual = FlagClientProvider.Entry.inDisplayOrder(unordered).map(\.key)

            #expect(actual == expected)
        }
    }
}
#endif
