// Each test is self-contained: it builds its own values and states its own expectations, so it
// can be copied into another file and still run. Nothing here is shared but the imports and the
// fixture file, Fixtures/flags.json. A test finds it through the Fixtures directory and appends the
// file name, as WASI's Foundation drops the file name's last character from a lookup that names a
// subdirectory.
//
// No test sleeps. A test that counts what a reload reports makes its iterator over `changes`,
// which subscribes it, before reloading; it then reloads once more with a document that changes
// only its "marker" key, so reading up to that key shows everything the first reload reported.

import ExperimentationServiceTestSupport
import FeatureFlags
import FeatureFlagsTesting
import Foundation
import JSONVendorModule
import Testing

@Suite("JSONVendor", .timeLimit(.minutes(1)))
struct JSONVendorTests {
    private struct Banner: Codable, Hashable, FlagValueConvertible {
        var title: String
        var priority: Int
        var tags: [String]
        var subtitle: String?
    }

    private enum CheckoutTest: String, Codable, FlagValueConvertible {
        case control, treatment
    }

    @Test("A JSON vendor made without a name is named JSONVendor")
    func defaultName() throws {
        let expected = "JSONVendor"

        let actual = try JSONVendor(Data("{}".utf8)).name

        #expect(actual == expected)
    }

    @Test("A JSON vendor made with a name has that name")
    func givenName() throws {
        let expected = "bundled"

        let actual = try JSONVendor(Data("{}".utf8), name: "bundled").name

        #expect(actual == expected)
    }

    @Test("The fixture file's values decode, each as its JSON shape", .tags(.fixture))
    func fixtureValues() throws {
        let url = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
            .appending(path: "flags.json")
        let document = try Data(contentsOf: url)
        let expected: [String: FlagValue] = [
            "new-checkout": .bool(true),
            "limit": .int(3),
            "ratio": .double(0.25),
            "theme": .string("dark"),
            "banner": .structure([
                "title": .string("Sale"),
                "priority": .int(2),
                "tags": .list([.string("spring"), .string("shoes")]),
                "subtitle": .null
            ]),
            "checkout-test": .string("treatment")
        ]

        let actual = try JSONVendor(document).values

        #expect(actual == expected)
    }

    @Test("Typed flags and an experiment resolve from the fixture file through a client", .tags(.fixture))
    func fixtureThroughClient() throws {
        let url = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
            .appending(path: "flags.json")
        let sut = FlagClient(vendor: try JSONVendor(Data(contentsOf: url), name: "bundled"))
        let expectedCheckout = FlagEvaluation(value: true, reason: .resolved(by: "bundled"))
        let expectedLimit = FlagEvaluation(value: 3, reason: .resolved(by: "bundled"))
        let expectedRatio = FlagEvaluation(value: 0.25, reason: .resolved(by: "bundled"))
        let expectedTheme = FlagEvaluation(value: "dark", reason: .resolved(by: "bundled"))
        let expectedBanner = FlagEvaluation(
            value: Banner(title: "Sale", priority: 2, tags: ["spring", "shoes"], subtitle: nil),
            reason: .resolved(by: "bundled")
        )
        let expectedVariant = FlagEvaluation(value: CheckoutTest.treatment, reason: .resolved(by: "bundled"))
        let expectedMissing = FlagEvaluation(value: "Welcome", reason: .default)

        let actualCheckout = sut.evaluation(of: FeatureFlag("new-checkout", default: false))
        let actualLimit = sut.evaluation(of: FeatureFlag("limit", default: 0))
        let actualRatio = sut.evaluation(of: FeatureFlag("ratio", default: 1.0))
        let actualTheme = sut.evaluation(of: FeatureFlag("theme", default: "light"))
        let actualBanner = sut.evaluation(of: FeatureFlag("banner", default: Banner(title: "", priority: 0, tags: [], subtitle: nil)))
        let actualVariant = sut.assignment(of: Experiment("checkout-test", control: CheckoutTest.control))
        let actualMissing = sut.evaluation(of: FeatureFlag("greeting", default: "Welcome"))

        #expect(actualCheckout == expectedCheckout)
        #expect(actualLimit == expectedLimit)
        #expect(actualRatio == expectedRatio)
        #expect(actualTheme == expectedTheme)
        #expect(actualBanner == expectedBanner)
        #expect(actualVariant == expectedVariant)
        #expect(actualMissing == expectedMissing)
    }

    @Test("A whole number gives a Double flag its value, as JSON writes 2.0 as 2")
    func wholeNumberForDouble() throws {
        let sut = FlagClient(vendor: try JSONVendor(Data(#"{"ratio": 2.0}"#.utf8)))
        let expected = FlagEvaluation(value: 2.0, reason: .resolved(by: "JSONVendor"))

        let actual = sut.evaluation(of: FeatureFlag("ratio", default: 1.0))

        #expect(actual == expected)
    }

    @Test("Resolving ignores the context")
    func ignoresContext() throws {
        let sut = try JSONVendor(Data(#"{"limit": 3}"#.utf8))
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["plan": .string("pro")])
        let expected: FlagValue? = .int(3)

        let actual = sut.resolve("limit", in: context)

        #expect(actual == expected)
    }

    @Test("A key the document doesn't hold resolves to nil")
    func missingKey() throws {
        let sut = try JSONVendor(Data(#"{"limit": 3}"#.utf8))
        let expected: FlagValue? = nil

        let actual = sut.resolve("theme", in: EvaluationContext())

        #expect(actual == expected)
    }

    @Test("An empty object gives a vendor with no values")
    func emptyObject() throws {
        let expected: [String: FlagValue] = [:]

        let actual = try JSONVendor(Data("{}".utf8)).values

        #expect(actual == expected)
    }

    @Test("Reloading answers the new document's values")
    func reloadReplacesValues() throws {
        let sut = try JSONVendor(Data(#"{"limit": 3, "theme": "dark"}"#.utf8))
        let expectedValues: [String: FlagValue] = ["limit": .int(4), "ratio": .double(0.5)]
        let expectedLimit: FlagValue? = .int(4)
        let expectedTheme: FlagValue? = nil

        try sut.reload(Data(#"{"limit": 4, "ratio": 0.5}"#.utf8))

        #expect(sut.values == expectedValues)
        #expect(sut.resolve("limit", in: EvaluationContext()) == expectedLimit)
        #expect(sut.resolve("theme", in: EvaluationContext()) == expectedTheme)
    }

    @Test("A reload reports each added, changed and removed key once, sorted, and no unchanged one")
    func reloadReportsChangedKeys() async throws {
        let sut = try JSONVendor(Data(#"{"limit": 3, "theme": "dark", "same": true, "gone": 1, "marker": 0}"#.utf8))
        let expected: [String] = ["added", "gone", "limit", "theme", "marker"]
        var iterator = sut.changes.makeAsyncIterator()

        try sut.reload(Data(#"{"limit": 4, "theme": "light", "same": true, "added": null, "marker": 0}"#.utf8))
        try sut.reload(Data(#"{"limit": 4, "theme": "light", "same": true, "added": null, "marker": 1}"#.utf8))
        var actual = [String]()
        while let key = try await iterator.next() {
            actual.append(key)
            if key == "marker" { break }
        }

        #expect(actual == expected)
    }

    @Test("A key whose value changes shape, or changes inside a structure, is reported")
    func reloadReportsNestedChanges() async throws {
        let sut = try JSONVendor(Data(#"{"banner": {"title": "Sale"}, "limit": 3, "same": [1], "marker": 0}"#.utf8))
        let expected: [String] = ["banner", "limit", "marker"]
        var iterator = sut.changes.makeAsyncIterator()

        try sut.reload(Data(#"{"banner": {"title": "Sale!"}, "limit": "3", "same": [1], "marker": 0}"#.utf8))
        try sut.reload(Data(#"{"banner": {"title": "Sale!"}, "limit": "3", "same": [1], "marker": 1}"#.utf8))
        var actual = [String]()
        while let key = try await iterator.next() {
            actual.append(key)
            if key == "marker" { break }
        }

        #expect(actual == expected)
    }

    @Test("Reloading the same values, written differently, reports nothing")
    func identicalReloadReportsNothing() async throws {
        let sut = try JSONVendor(Data(#"{"limit": 3, "theme": "dark", "marker": 0}"#.utf8))
        let expected: [String] = ["marker"]
        var iterator = sut.changes.makeAsyncIterator()

        try sut.reload(Data(#"{ "theme" : "dark", "limit" : 3.0, "marker" : 0 }"#.utf8))
        try sut.reload(Data(#"{"limit": 3, "theme": "dark", "marker": 1}"#.utf8))
        var actual = [String]()
        while let key = try await iterator.next() {
            actual.append(key)
            if key == "marker" { break }
        }

        #expect(actual == expected)
    }

    @Test("A flag's stream emits its new value after a reload changes it, and nothing for other keys")
    func flagStreamAfterReload() async throws {
        let flag = FeatureFlag("limit", default: 0)
        let vendor = try JSONVendor(Data(#"{"limit": 3, "theme": "dark"}"#.utf8))
        let sut = FlagClient(vendor: vendor)
        let expected: [Int?] = [3, 4, 5]
        var iterator = sut.values(of: flag).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        try vendor.reload(Data(#"{"limit": 4, "theme": "dark"}"#.utf8))
        let actualReloaded = try await iterator.next()
        try vendor.reload(Data(#"{"limit": 4, "theme": "light"}"#.utf8))
        try vendor.reload(Data(#"{"limit": 5, "theme": "light"}"#.utf8))
        let actualLast = try await iterator.next()
        let actual = [actualInitial, actualReloaded, actualLast]

        #expect(actual == expected)
    }

    @Test("A key a reload removes gives the flag its default value")
    func removedKeyGivesDefault() async throws {
        let flag = FeatureFlag("theme", default: "light")
        let vendor = try JSONVendor(Data(#"{"theme": "dark"}"#.utf8))
        let sut = FlagClient(vendor: vendor)
        let expectedStreamed: String? = "light"
        let expectedEvaluation = FlagEvaluation(value: "light", reason: .default)
        var iterator = sut.values(of: flag).makeAsyncIterator()
        _ = try await iterator.next()

        try vendor.reload(Data("{}".utf8))
        let actualStreamed = try await iterator.next()

        #expect(actualStreamed == expectedStreamed)
        #expect(sut.evaluation(of: flag) == expectedEvaluation)
    }

    @Test("A document that isn't a JSON object throws MalformedDocument", arguments: [
        "",
        "not json",
        #"{"limit": 3"#,
        #"[{"limit": 3}]"#,
        #""limit""#,
        "3",
        "null"
    ])
    func malformedInit(document: String) {
        let input = Data(document.utf8)

        #expect(throws: MalformedDocument()) {
            try JSONVendor(input)
        }
    }

    @Test("Reloading a document that isn't a JSON object throws MalformedDocument and keeps the values", arguments: [
        "",
        "not json",
        #"{"limit": 4"#,
        #"[{"limit": 4}]"#,
        "null"
    ])
    func malformedReload(document: String) async throws {
        let sut = try JSONVendor(Data(#"{"limit": 3, "marker": 0}"#.utf8))
        let input = Data(document.utf8)
        let expectedValues: [String: FlagValue] = ["limit": .int(3), "marker": .int(0)]
        let expectedChanges: [String] = ["marker"]
        var iterator = sut.changes.makeAsyncIterator()

        #expect(throws: MalformedDocument()) {
            try sut.reload(input)
        }
        let actualValues = sut.values
        try sut.reload(Data(#"{"limit": 3, "marker": 1}"#.utf8))
        var actualChanges = [String]()
        while let key = try await iterator.next() {
            actualChanges.append(key)
            if key == "marker" { break }
        }

        #expect(actualValues == expectedValues)
        #expect(actualChanges == expectedChanges)
    }

    @Test("A released vendor's changes sequence ends")
    func changesEndOnRelease() async throws {
        var sut: JSONVendor? = try JSONVendor(Data(#"{"limit": 3}"#.utf8))
        let expected: String? = nil
        var iterator = try #require(sut).changes.makeAsyncIterator()

        sut = nil
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("JSONVendor keeps every rule of a vendor, when each new set of values is reloaded as a document")
    func conformance() async {
        let sut = VendorConformance(
            makeVendor: { values in try JSONVendor(JSONEncoder().encode(values)) },
            replaceValues: { vendor, values in try vendor.reload(JSONEncoder().encode(values)) }
        )

        await sut.check()
    }
}
