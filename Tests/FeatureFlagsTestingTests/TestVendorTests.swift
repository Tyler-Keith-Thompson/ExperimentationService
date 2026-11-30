// Each test is self-contained: it builds its own values and states its own expectations, so it
// can be copied into another file and still run. The vendor shared by the pinning tests is the
// point of them: one vendor, many tests, each seeing only what it pins. No test sleeps: a stream's
// first element is requested before the vendor changes, which subscribes it to the changes.

import Afluent
import FeatureFlags
import FeatureFlagsTesting
import Testing

private let sharedVendor = TestVendor(["new-checkout": .bool(false), "limit": .int(1)])

@Suite("TestVendor", .timeLimit(.minutes(1)))
struct TestVendorTests {
    @Test("A test that pins a value reads it", .flagValues(["new-checkout": .bool(true)]))
    func pinnedValue() {
        let sut = FlagClient(vendor: sharedVendor)
        let expected = FlagEvaluation(value: true, reason: .resolved(by: "TestVendor"))

        let actual = sut.evaluation(of: FeatureFlag("new-checkout", default: false))

        #expect(actual == expected)
    }

    @Test("A test without the trait, beside one that pins, reads the vendor's own value")
    func unpinnedValue() {
        let sut = FlagClient(vendor: sharedVendor)
        let expected = false

        let actual = sut.value(of: FeatureFlag("new-checkout", default: true))

        #expect(actual == expected)
    }

    @Test("A key nobody sets or pins gives the flag's default value, for reason default")
    func missingKey() {
        let sut = FlagClient(vendor: TestVendor())
        let expected = FlagEvaluation(value: "fallback", reason: .default)

        let actual = sut.evaluation(of: FeatureFlag("title", default: "fallback"))

        #expect(actual == expected)
    }

    @Test("Pinned values reach the tasks a test starts", .flagValues(["limit": .int(7)]))
    func pinnedInChildTask() async {
        let sut = FlagClient(vendor: sharedVendor)
        let expected = 7

        let actual = await Task { sut.value(of: FeatureFlag("limit", default: 0)) }.value

        #expect(actual == expected)
    }

    @Test("A pinned value wins over the value the test sets", .flagValues(["limit": .int(7)]))
    func pinWinsOverUpdate() {
        let vendor = TestVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        let expected = 7

        vendor.updateValue(.int(3), forKey: "limit")
        let actual = sut.value(of: FeatureFlag("limit", default: 0))

        #expect(actual == expected)
    }

    @Test("A change the test drives through the vendor reaches the flag's stream")
    func changeReachesStream() async throws {
        let vendor = TestVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        let expectedInitial: Int? = 1
        let expectedUpdated: Int? = 2
        var iterator = sut.values(of: FeatureFlag("limit", default: 0)).makeAsyncIterator()

        let actualInitial = try await iterator.next()
        vendor.updateValue(.int(2), forKey: "limit")
        let actualUpdated = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualUpdated == expectedUpdated)
    }

    @Test("Removing a value the test set gives the flag its default value, on the stream too")
    func removeReachesStream() async throws {
        let vendor = TestVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor)
        let expectedRemoved: FlagValue? = .int(1)
        let expectedDefault: Int? = 0
        var iterator = sut.values(of: FeatureFlag("limit", default: 0)).makeAsyncIterator()
        _ = try await iterator.next()

        let actualRemoved = vendor.removeValue(forKey: "limit")
        let actualDefault = try await iterator.next()

        #expect(actualRemoved == expectedRemoved)
        #expect(actualDefault == expectedDefault)
    }

    @Test("updateValue returns the value the key had")
    func updateReturnsPrevious() {
        let vendor = TestVendor(["limit": .int(1)])
        let expectedFirst: FlagValue? = .int(1)
        let expectedSecond: FlagValue? = .int(2)

        let actualFirst = vendor.updateValue(.int(2), forKey: "limit")
        let actualSecond = vendor.updateValue(.int(3), forKey: "limit")

        #expect(actualFirst == expectedFirst)
        #expect(actualSecond == expectedSecond)
    }

    @Test("A TestVendor reports the name it is given")
    func name() {
        let expectedDefault = "TestVendor"
        let expectedGiven = "Fixture"

        let actualDefault = TestVendor().name
        let actualGiven = TestVendor(name: "Fixture").name

        #expect(actualDefault == expectedDefault)
        #expect(actualGiven == expectedGiven)
    }
}

@Suite("flagValues trait on a suite", .flagValues(["limit": .int(5), "title": .string("Suite")]))
struct FlagValuesSuiteTraitTests {
    @Test("A suite's pinned values reach its tests")
    func suiteValues() {
        let sut = FlagClient(vendor: sharedVendor)
        let expected = 5

        let actual = sut.value(of: FeatureFlag("limit", default: 0))

        #expect(actual == expected)
    }

    @Test("A test's pinned value wins over its suite's, and the suite's others still reach it",
          .flagValues(["limit": .int(9)]))
    func testWinsOverSuite() {
        let sut = FlagClient(vendor: sharedVendor)
        let expectedLimit = 9
        let expectedTitle = "Suite"

        let actualLimit = sut.value(of: FeatureFlag("limit", default: 0))
        let actualTitle = sut.value(of: FeatureFlag("title", default: ""))

        #expect(actualLimit == expectedLimit)
        #expect(actualTitle == expectedTitle)
    }
}
