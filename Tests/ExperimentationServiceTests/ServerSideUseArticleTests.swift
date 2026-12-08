// The samples of the Server-side use article (ExperimentationService.docc/ServerSideUse.md),
// copied verbatim, so the article cannot drift from the code. The request functions run against a
// client over a StaticVendor; the OFREP samples only make a client and a vendor, and never resolve
// through them. Each test runs inside its own test container, which registers a mocked client and
// transport and a TestClock, so making a vendor reaches no network and no other test's
// registrations. OFREPVendorModuleTests covers the vendor's own per-context fetches.

import Clocks
import DependencyInjection
import ExperimentationService
import Foundation
import Mockable
import RESTService
import RESTServiceURLSession
import Testing

@Suite("Server-side use article", .timeLimit(.minutes(1)))
struct ServerSideUseArticleTests {
    // WASI builds no OFREPVendorModule (NON_WASI_TARGETS in scripts/modules.py), so the
    // umbrella has no OFREPVendor there.
    #if canImport(OFREPVendorModule)
    @Test("Each request locks the flag for its own user, and ending one user's session leaves the others' locks")
    func requestsKeepTheirOwnLocks() async throws {
        let flagsServer = try #require(URL(string: "https://flags.example.com"))
        let vendor = StaticVendor(["checkout-layout": .string("single-page")])
        let client = FlagClient(vendor: vendor)
        let expectedAdaLocked = "single-page"
        let expectedGrace = "stepped"
        let expectedAdaAfterSession = "stepped"

        await withTestContainer {
            Container.RESTService.register { _ in MockRESTService() }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }

            func makeFlagClient(flagsServer: URL) -> FlagClient {
                FlagClient(vendor: OFREPVendor(baseURL: flagsServer))
            }

            let checkoutLayout = FeatureFlag("checkout-layout", default: "classic")

            func checkoutPage(for userID: String, client: FlagClient) async -> String {
                let context = EvaluationContext(targetingKey: userID)
                await client.prepare(for: context)
                return client.lock(checkoutLayout, in: context)
            }

            func endSession(for userID: String, client: FlagClient) {
                client.unlockAll(in: EvaluationContext(targetingKey: userID))
            }

            let served = makeFlagClient(flagsServer: flagsServer)
            let actualAdaLocked = await checkoutPage(for: "ada", client: client)
            vendor.updateValue(.string("stepped"), forKey: "checkout-layout")
            let actualAdaAgain = await checkoutPage(for: "ada", client: client)
            let actualGrace = await checkoutPage(for: "grace", client: client)
            endSession(for: "ada", client: client)
            let actualAdaAfterSession = await checkoutPage(for: "ada", client: client)

            #expect(served.vendors.first is OFREPVendor)
            #expect(actualAdaLocked == expectedAdaLocked)
            #expect(actualAdaAgain == expectedAdaLocked)
            #expect(actualGrace == expectedGrace)
            #expect(actualAdaAfterSession == expectedAdaAfterSession)
        }
    }

    @Test("A vendor is made with the context cache limits it is given")
    func contextCacheLimits() throws {
        let flagsServer = try #require(URL(string: "https://flags.example.com"))
        let expectedCount = 10_000
        let expectedAge = Duration.seconds(30)

        try withTestContainer {
            Container.RESTService.register { _ in MockRESTService() }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }

            let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10_000, maxAge: .seconds(30))
            let vendor = OFREPVendor(baseURL: flagsServer, contextCacheLimits: limits)

            #expect(limits.countLimit == expectedCount)
            #expect(limits.maxAge == expectedAge)
            #expect(vendor.status == .notLoaded)
        }
    }
    #endif
}
