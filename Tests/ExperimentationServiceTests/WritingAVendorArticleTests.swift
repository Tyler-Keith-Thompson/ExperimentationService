// The samples of the Writing a vendor article (ExperimentationService.docc/WritingAVendor.md),
// copied verbatim, so the article cannot drift from the code: the vendor, its use in a client, and
// the article's three tests. A line the article follows with a `// value` comment is wrapped in an
// assertion of that value.

import ExperimentationService
import FeatureFlagsTesting
import Synchronization
import Testing

final class RemoteConfigVendor: Vendor {
    private let store = FlagValueStore()
    // `false` until the first fetch arrives.
    private let fetched = Atomic(false)

    let name = "RemoteConfig"

    var changes: AnyAsyncSequence<String> {
        store.changes
    }

    func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue? {
        guard fetched.load(ordering: .acquiring) else {
            throw .notReady
        }
        return store[key]
    }

    func receive(_ values: [String: FlagValue]) {
        // Ready first, then the values: a resolve in between answers nil for a moment, and the
        // keys reported next correct it. The other order could report a key while still not ready.
        fetched.store(true, ordering: .releasing)
        store.replaceValues(with: values)
    }
}

@Suite("Writing a vendor article", .timeLimit(.minutes(1)))
struct WritingAVendorArticleTests {
    @Test("A vendor that throws passes the flag to the next vendor, and answers once it has fetched")
    func returnNilOrThrow() {
        let expectedBeforeFetch = FlagEvaluation<Bool>.Reason.resolved(by: "bundled")
        let expectedAfterFetch = FlagEvaluation<Bool>.Reason.resolved(by: "RemoteConfig")

        let vendor = RemoteConfigVendor()
        let bundled = StaticVendor(["new-checkout": .bool(false)], name: "bundled")
        let client = FlagClient(vendors: [vendor, bundled])
        let newCheckout = FeatureFlag("new-checkout", default: false)

        let actualBeforeFetch = client.evaluation(of: newCheckout).reason
        vendor.receive(["new-checkout": .bool(true)])
        let actualAfterFetch = client.evaluation(of: newCheckout).reason

        #expect(actualBeforeFetch == expectedBeforeFetch)
        #expect(actualAfterFetch == expectedAfterFetch)
    }

    @Test("A key the vendor doesn't know gives the flag its default value, for reason default")
    func unknownKey() {
        let vendor = RemoteConfigVendor()
        vendor.receive(["new-checkout": .bool(true)])
        let sut = FlagClient(vendor: vendor)
        let expected = FlagEvaluation(value: 3, reason: .default)

        let actual = sut.evaluation(of: FeatureFlag("checkout-limit", default: 3))

        #expect(actual == expected)
    }

    @Test("Receiving values reports each key whose value changed, after the new value is in place")
    func reportChanges() async throws {
        let vendor = RemoteConfigVendor()
        vendor.receive(["new-checkout": .bool(false), "dark-mode": .bool(true)])
        let sut = FlagClient(vendor: vendor)
        let newCheckout = FeatureFlag("new-checkout", default: false)
        let expectedInitial: Bool? = false
        let expectedChanged: Bool? = true

        var values = sut.values(of: newCheckout).makeAsyncIterator()
        let actualInitial = try await values.next()
        vendor.receive(["new-checkout": .bool(true), "dark-mode": .bool(true)])
        let actualChanged = try await values.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualChanged == expectedChanged)
    }

    @Test("A vendor that hasn't fetched gives a flag its default value, for reason error(vendorNotReady)")
    func notFetched() {
        let client = FlagClient(vendor: RemoteConfigVendor())

        let actual = client.evaluation(of: FeatureFlag("new-checkout", default: false))

        #expect(actual == FlagEvaluation(value: false, reason: .error(.vendorNotReady)))
    }

    @Test("RemoteConfigVendor keeps the rules of a vendor")
    func conformance() async {
        let conformance = VendorConformance(
            makeVendor: { values in
                let vendor = RemoteConfigVendor()
                vendor.receive(values)
                return vendor
            },
            replaceValues: { vendor, values in vendor.receive(values) }
        )

        await conformance.check()
    }

    @Test("The new checkout is on when the flag is", .flagValues(["new-checkout": .bool(true)]))
    func newCheckoutOn() {
        let client = FlagClient(vendor: TestVendor())

        let actual = client.value(of: FeatureFlag("new-checkout", default: false))

        #expect(actual == true)
    }
}
