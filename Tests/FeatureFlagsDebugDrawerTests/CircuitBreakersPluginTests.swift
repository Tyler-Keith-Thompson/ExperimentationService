// The tests run on the Mac; Linux builds this target empty, without DebugDrawer.
// Each test is self-contained: it builds its own client, breakers and plugin, and hosts the plugin's
// view on its own.
#if os(macOS)
import DebugDrawer
import FeatureFlags
import Foundation
import SwiftUI
import Testing
import ViewInspector
@testable import FeatureFlagsDebugDrawer

@MainActor
@Suite("CircuitBreakersPlugin", .serialized, .timeLimit(.minutes(1)))
struct CircuitBreakersPluginTests {
    @Test("The plugin is Circuit Breakers, in the App category beside Feature Flags")
    func identity() throws {
        let breakers = [CircuitBreaker("payments")]
        let expectedID = "FeatureFlagsDebugDrawer.CircuitBreakersPlugin"

        let sut = try CircuitBreakersPlugin(client: FlagClient(vendors: []), breakers: breakers)

        #expect(sut.id == expectedID)
        #expect(sut.title == "Circuit Breakers")
        #expect(sut.category == "App")
        #expect(sut.icon == "bolt.slash")
        #expect(sut.breakers == breakers)
        #expect(sut.client.vendors.isEmpty)
    }

    @Test("Two breakers with one name throw DuplicateName, whatever their vendor keys")
    func duplicateName() {
        func makePlugin() throws(CircuitBreakersPlugin.DuplicateName) -> CircuitBreakersPlugin {
            try CircuitBreakersPlugin(client: FlagClient(vendors: []), breakers: [CircuitBreaker("payments"), CircuitBreaker("payments")])
        }
        func makePluginWithVendorKeys() throws(CircuitBreakersPlugin.DuplicateName) -> CircuitBreakersPlugin {
            try CircuitBreakersPlugin(
                client: FlagClient(vendors: []),
                breakers: [CircuitBreaker("payments", vendorKey: "payments-kill"), CircuitBreaker("payments")]
            )
        }

        #expect(throws: CircuitBreakersPlugin.DuplicateName()) { try makePlugin() }
        #expect(throws: CircuitBreakersPlugin.DuplicateName()) { try makePluginWithVendorKeys() }
    }

    @Test("Breakers with different names are listed, whatever their vendor keys")
    func distinctNames() throws {
        let breakers = [CircuitBreaker("payments", vendorKey: "kill"), CircuitBreaker("search", vendorKey: "kill")]

        let sut = try CircuitBreakersPlugin(client: FlagClient(vendors: []), breakers: breakers)

        #expect(sut.breakers == breakers)
    }

    @Test("The drawer's search offers resetting every breaker's override, found by \"breakers\" and \"override\" too, leaving other trips")
    func action() throws {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let client = FlagClient(vendors: [])
        client.trip(payments, by: .override)
        client.trip(search, by: .override)
        client.trip(search)
        let sut = try CircuitBreakersPlugin(client: client, breakers: [payments, search])
        let expectedTitles = ["Reset every circuit breaker's override"]
        let expectedPayments = CircuitBreaker.State.reset
        let expectedSearch = CircuitBreaker.State.tripped([.code])

        let actual = try #require(sut.actions.first)
        actual.perform()

        #expect(sut.actions.map(\.title) == expectedTitles)
        #expect(actual.keywords.contains("breakers"))
        #expect(actual.keywords.contains("override"))
        #expect(client.state(of: payments) == expectedPayments)
        #expect(client.state(of: search) == expectedSearch)
    }

    @Test("Registering the plugin lists it in the drawer")
    func registers() throws {
        let suite = "CircuitBreakersPluginTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sut = try CircuitBreakersPlugin(client: FlagClient(vendors: []), breakers: [CircuitBreaker("payments")])
        let drawer = DebugDrawer(defaults: defaults)
        let expected = ["Circuit Breakers"]

        drawer.registerGlobal(sut)

        let actual = drawer.globalPlugins.filter { $0.id == sut.id }.map(\.title)
        drawer.unregisterGlobal(id: sut.id)
        #expect(actual == expected)
    }

    @Test("Each breaker shows its state, tripped ones naming what tripped them, and only an override offers Reset")
    func showsStates() throws {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let limits = CircuitBreaker("limits")
        let client = FlagClient(vendors: [])
        client.trip(payments, by: .override)
        client.trip(payments)
        client.trip(limits, by: .healthCheck)
        let sut = try CircuitBreakersPlugin(client: client, breakers: [payments, search, limits])
        let resetPayments = "Remove the override on payments"
        let tripSearch = "Trip search by override"
        let tripLimits = "Trip limits by override"

        let view = try sut.body.inspect()

        #expect(throws: Never.self) { try view.find(text: "Tripped by app code and an override: its flags have their off values") }
        #expect(throws: Never.self) { try view.find(text: "Reset: its flags resolve as usual") }
        #expect(throws: Never.self) { try view.find(text: "Tripped by its health check: its flags have their off values") }
        #expect(throws: Never.self) { try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == resetPayments } }
        #expect(throws: Never.self) { try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == tripSearch } }
        #expect(throws: Never.self) { try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == tripLimits } }
    }

    @Test("A breaker tripped by every source names them all, in the order the sources are declared")
    func showsEverySource() throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let client = FlagClient(vendor: StaticVendor(["payments-kill": .bool(true)]))
        client.trip(payments, by: .healthCheck)
        client.trip(payments, by: .override)
        client.trip(payments)
        let sut = try CircuitBreakersPlugin(client: client, breakers: [payments])
        let expected = "Tripped by app code, an override, its vendor flag, and its health check: its flags have their off values"

        let actual = try sut.body.inspect().find(text: expected).string()

        #expect(actual == expected)
    }

    @Test("A breaker its vendor flag trips shows that, and offers Trip")
    func showsVendorTrip() throws {
        let payments = CircuitBreaker("payments", vendorKey: "payments-kill")
        let client = FlagClient(vendor: StaticVendor(["payments-kill": .bool(true)]))
        let sut = try CircuitBreakersPlugin(client: client, breakers: [payments])

        let view = try sut.body.inspect()

        #expect(throws: Never.self) { try view.find(text: "Tripped by its vendor flag: its flags have their off values") }
        #expect(throws: Never.self) { try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Trip payments by override" } }
    }

    @Test("Reset's hint names the sources that keep the breaker tripped once its override is gone")
    func resetHintNamesOtherSources() throws {
        let payments = CircuitBreaker("payments")
        let client = FlagClient(vendors: [])
        client.trip(payments, by: .override)
        client.trip(payments, by: .healthCheck)
        client.trip(payments)
        let sut = try CircuitBreakersPlugin(client: client, breakers: [payments])
        let expected = "Stays tripped by app code and its health check"

        let button = try sut.body.inspect().find(ViewType.Button.self) {
            try $0.accessibilityLabel().string() == "Remove the override on payments"
        }
        let actual = try button.accessibilityHint().string()

        #expect(actual == expected)
    }

    @Test("Reset has no hint when the override alone has the breaker tripped, nor Trip when other sources do")
    func noHintWithoutOtherSources() throws {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let client = FlagClient(vendors: [])
        client.trip(payments, by: .override)
        client.trip(search)
        let sut = try CircuitBreakersPlugin(client: client, breakers: [payments, search])
        let expected = ""

        let view = try sut.body.inspect()
        let resetButton = try view.find(ViewType.Button.self) {
            try $0.accessibilityLabel().string() == "Remove the override on payments"
        }
        let tripButton = try view.find(ViewType.Button.self) {
            try $0.accessibilityLabel().string() == "Trip search by override"
        }
        let actualReset = try resetButton.accessibilityHint().string()
        let actualTrip = try tripButton.accessibilityHint().string()

        #expect(actualReset == expected)
        #expect(actualTrip == expected)
    }

    @Test("The plugin's Trip and Reset buttons trip and reset breakers by an override through its client")
    func pluginButtons() throws {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let client = FlagClient(vendors: [])
        client.trip(search, by: .override)
        client.trip(search)
        let sut = try CircuitBreakersPlugin(client: client, breakers: [payments, search])
        let expectedPayments = CircuitBreaker.State.tripped([.override])
        let expectedSearch = CircuitBreaker.State.tripped([.code])

        try sut.body.inspect().find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Trip payments by override" }.tap()
        try sut.body.inspect().find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Remove the override on search" }.tap()

        #expect(client.state(of: payments) == expectedPayments)
        #expect(client.state(of: search) == expectedSearch)
    }

    @Test("With no breakers, the list says so")
    func noBreakers() throws {
        let expected = "No circuit breakers are listed"
        let sut = try CircuitBreakersPlugin(client: FlagClient(vendors: []), breakers: [])

        let actual = try sut.body.inspect().find(text: expected).string()

        #expect(actual == expected)
    }

    @Test("Tapping Trip trips the breaker by an override, shutting off its flag, and the row offers Reset")
    func trip() async throws {
        let payments = CircuitBreaker("payments")
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let sut = CircuitBreakersView(
            breakers: [payments],
            state: { client.state(of: $0) },
            onTrip: { client.trip($0, by: .override) },
            onReset: { client.reset($0, by: .override) }
        )
        let expected = FlagEvaluation(value: false, reason: .circuitBreaker)
        let resetPayments = "Remove the override on payments"

        try await ViewHosting.host(sut) {
            try await sut.inspection.inspect { view in
                try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Trip payments by override" }.tap()
            }

            try await sut.inspection.inspect { view in
                let actual = client.evaluation(of: newCheckout)

                #expect(actual == expected)
                #expect(throws: Never.self) { try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == resetPayments } }
            }
        }
    }

    @Test("Tapping Reset resets a breaker's override, and the row offers Trip")
    func reset() async throws {
        let payments = CircuitBreaker("payments")
        let client = FlagClient(vendors: [])
        client.trip(payments, by: .override)
        let sut = CircuitBreakersView(
            breakers: [payments],
            state: { client.state(of: $0) },
            onTrip: { client.trip($0, by: .override) },
            onReset: { client.reset($0, by: .override) }
        )
        let tripPayments = "Trip payments by override"

        try await ViewHosting.host(sut) {
            try await sut.inspection.inspect { view in
                try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Remove the override on payments" }.tap()
            }

            try await sut.inspection.inspect { view in
                #expect(client.state(of: payments) == .reset)
                #expect(throws: Never.self) { try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == tripPayments } }
            }
        }
    }

    @Test("Reset All resets every breaker's override, leaving other trips, and is disabled once no override is left")
    func resetAll() async throws {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let client = FlagClient(vendors: [])
        client.trip(payments, by: .override)
        client.trip(search, by: .override)
        client.trip(search)
        let expectedSearch = CircuitBreaker.State.tripped([.code])
        let sut = CircuitBreakersView(
            breakers: [payments, search],
            state: { client.state(of: $0) },
            onTrip: { client.trip($0, by: .override) },
            onReset: { client.reset($0, by: .override) }
        )

        try await ViewHosting.host(sut) {
            try await sut.inspection.inspect { view in
                let isDisabled = try view.find(button: "Reset All").isDisabled()

                #expect(!isDisabled)
                try view.find(button: "Reset All").tap()
            }

            try await sut.inspection.inspect { view in
                let isDisabled = try view.find(button: "Reset All").isDisabled()

                #expect(client.state(of: payments) == .reset)
                #expect(client.state(of: search) == expectedSearch)
                #expect(isDisabled)
            }
        }
    }

    @Test("Reset All is disabled while breakers are tripped by sources other than an override")
    func resetAllDisabledWithoutOverride() async throws {
        let payments = CircuitBreaker("payments")
        let client = FlagClient(vendors: [])
        client.trip(payments)
        client.trip(payments, by: .healthCheck)
        let sut = CircuitBreakersView(
            breakers: [payments],
            state: { client.state(of: $0) },
            onTrip: { client.trip($0, by: .override) },
            onReset: { client.reset($0, by: .override) }
        )

        try await ViewHosting.host(sut) {
            try await sut.inspection.inspect { view in
                let isDisabled = try view.find(button: "Reset All").isDisabled()

                #expect(isDisabled)
            }
        }
    }

    @Test("Refresh shows a breaker the app tripped since the list was drawn")
    func refresh() async throws {
        let payments = CircuitBreaker("payments")
        let client = FlagClient(vendors: [])
        let sut = CircuitBreakersView(
            breakers: [payments],
            state: { client.state(of: $0) },
            onTrip: { client.trip($0, by: .override) },
            onReset: { client.reset($0, by: .override) }
        )

        try await ViewHosting.host(sut) {
            try await sut.inspection.inspect { view in
                client.trip(payments)
                try view.find(button: "Refresh").tap()
            }

            try await sut.inspection.inspect { view in
                #expect(throws: Never.self) { try view.find(text: "Tripped by app code: its flags have their off values") }
            }
        }
    }

    @Test("The list reads the states again as it appears")
    func readsOnAppear() async throws {
        let payments = CircuitBreaker("payments")
        let client = FlagClient(vendors: [])
        let sut = CircuitBreakersView(
            breakers: [payments],
            state: { client.state(of: $0) },
            onTrip: { client.trip($0, by: .override) },
            onReset: { client.reset($0, by: .override) }
        )
        // Tripped after the view read its states in its initializer, before it appears.
        client.trip(payments)

        try await ViewHosting.host(sut) {
            try await sut.inspection.inspect { view in
                #expect(throws: Never.self) { try view.find(text: "Tripped by app code: its flags have their off values") }
            }
        }
    }
}
#endif
