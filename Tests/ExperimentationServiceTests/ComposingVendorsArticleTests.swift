// The samples of the Composing vendors article (ExperimentationService.docc/ComposingVendors.md),
// copied verbatim, so the article cannot drift from the code. A line the article follows with a
// `// value` comment is wrapped in an assertion of that value. The OFREP sample only builds a
// client and never refreshes, so no test reaches the network. It makes its vendor inside a test
// container that registers a mocked client and transport and a TestClock: other tests in this
// target open test containers, and resolving outside one while they do is a fatal error.

import Clocks
import DependencyInjection
import ExperimentationService
import Foundation
import Mockable
import RESTService
import RESTServiceURLSession
import Testing

@Suite("Composing vendors article")
struct ComposingVendorsArticleTests {
    @Test("The first vendor that answers wins, and a vendor without the key passes it to the next")
    func priorityOrder() {
        let remote = StaticVendor(["new-checkout": .bool(false)], name: "remote")
        let bundled = StaticVendor(["new-checkout": .bool(true), "dark-mode": .bool(true)], name: "bundled")
        let client = FlagClient(vendors: [remote, bundled])
        let expectedNewCheckout = FlagEvaluation(value: false, reason: .resolved(by: "remote"))
        let expectedDarkMode = FlagEvaluation(value: true, reason: .resolved(by: "bundled"))

        let actualNewCheckout = client.evaluation(of: FeatureFlag("new-checkout", default: true))
        let actualDarkMode = client.evaluation(of: FeatureFlag("dark-mode", default: false))

        #expect(actualNewCheckout == expectedNewCheckout)
        #expect(actualDarkMode == expectedDarkMode)
    }

    @Test("A JSON vendor answers from its document, and a reload that drops a key gives the flag its default")
    func jsonDocument() throws {
        let expectedLoaded = 5
        let expectedReloaded = 3

        let document = Data(#"{"new-checkout": true, "checkout-limit": 5}"#.utf8)
        let json = try JSONVendor(document, name: "bundled")
        let client = FlagClient(vendor: json)

        let actualLoaded = client.value(of: FeatureFlag("checkout-limit", default: 3))

        try json.reload(Data(#"{"new-checkout": false}"#.utf8))
        let actualReloaded = client.value(of: FeatureFlag("checkout-limit", default: 3))

        #expect(actualLoaded == expectedLoaded)
        #expect(actualReloaded == expectedReloaded)
    }

    @Test("A document that isn't a JSON object throws MalformedDocument")
    func malformedDocument() {
        let document = Data("[true]".utf8)

        #expect(throws: MalformedDocument.self) {
            try JSONVendor(document)
        }
    }

    // WASI builds no OFREPVendorModule (NON_WASI_TARGETS in scripts/modules.py), so the
    // umbrella has no OFREPVendor there.
    #if canImport(OFREPVendorModule)
    @Test("An OFREP vendor that hasn't refreshed throws VendorError.notReady, so the vendor behind it answers")
    func ofrepBeforeItsFirstRefresh() throws {
        let flagsServer = try #require(URL(string: "https://flags.example.com"))
        let expected = FlagEvaluation(value: false, reason: .resolved(by: "bundled"))

        withTestContainer {
            Container.RESTService.register { _ in MockRESTService() }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }

            func makeClient(flagsServer: URL, userID: String) -> FlagClient {
                let ofrep = OFREPVendor(baseURL: flagsServer, context: EvaluationContext(targetingKey: userID))
                let bundled = StaticVendor(["new-checkout": .bool(false)], name: "bundled")
                return FlagClient(vendors: [ofrep, bundled])
            }

            let sut = makeClient(flagsServer: flagsServer, userID: "user-42")
            let actual = sut.evaluation(of: FeatureFlag("new-checkout", default: true))

            #expect(actual == expected)
            #expect(throws: VendorError.notReady) {
                try sut.vendors[0].resolve("new-checkout", in: EvaluationContext())
            }
        }
    }
    #endif
}
