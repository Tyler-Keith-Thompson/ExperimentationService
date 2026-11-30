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

    @Test("Two breakers with one name throw DuplicateName")
    func duplicateName() {
        func makePlugin() throws(CircuitBreakersPlugin.DuplicateName) -> CircuitBreakersPlugin {
            try CircuitBreakersPlugin(client: FlagClient(vendors: []), breakers: [CircuitBreaker("payments"), CircuitBreaker("payments")])
        }

        #expect(throws: CircuitBreakersPlugin.DuplicateName()) { try makePlugin() }
    }

    @Test("The drawer's search offers resetting every breaker, found by \"breakers\" too")
    func action() throws {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let client = FlagClient(vendors: [])
        client.trip(payments)
        client.trip(search)
        let sut = try CircuitBreakersPlugin(client: client, breakers: [payments, search])
        let expectedTitles = ["Reset every circuit breaker"]

        let actual = try #require(sut.actions.first)
        actual.perform()

        #expect(sut.actions.map(\.title) == expectedTitles)
        #expect(actual.keywords.contains("breakers"))
        #expect(client.state(of: payments) == .reset)
        #expect(client.state(of: search) == .reset)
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

    @Test("Each breaker shows its state, tripped ones saying their flags are off")
    func showsStates() throws {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let client = FlagClient(vendors: [])
        client.trip(payments)
        let sut = try CircuitBreakersPlugin(client: client, breakers: [payments, search])

        let view = try sut.body.inspect()

        #expect(throws: Never.self) { try view.find(text: "Tripped: its flags have their off values") }
        #expect(throws: Never.self) { try view.find(text: "Reset: its flags resolve as usual") }
        #expect(throws: Never.self) { try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Reset payments" } }
        #expect(throws: Never.self) { try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Trip search" } }
    }

    @Test("The plugin's Trip and Reset buttons trip and reset breakers through its client")
    func pluginButtons() throws {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let client = FlagClient(vendors: [])
        client.trip(search)
        let sut = try CircuitBreakersPlugin(client: client, breakers: [payments, search])

        try sut.body.inspect().find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Trip payments" }.tap()
        try sut.body.inspect().find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Reset search" }.tap()

        #expect(client.state(of: payments) == .tripped)
        #expect(client.state(of: search) == .reset)
    }

    @Test("With no breakers, the list says so")
    func noBreakers() throws {
        let expected = "No circuit breakers are listed"
        let sut = try CircuitBreakersPlugin(client: FlagClient(vendors: []), breakers: [])

        let actual = try sut.body.inspect().find(text: expected).string()

        #expect(actual == expected)
    }

    @Test("Tapping Trip trips the breaker, shutting off its flag, and the row offers Reset")
    func trip() async throws {
        let payments = CircuitBreaker("payments")
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let sut = CircuitBreakersView(
            breakers: [payments],
            state: { client.state(of: $0) },
            onTrip: { client.trip($0) },
            onReset: { client.reset($0) }
        )
        let expected = FlagEvaluation(value: false, reason: .circuitBreaker)

        try await ViewHosting.host(sut) {
            try await sut.inspection.inspect { view in
                try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Trip payments" }.tap()
            }

            try await sut.inspection.inspect { view in
                let actual = client.evaluation(of: newCheckout)

                #expect(actual == expected)
                #expect(throws: Never.self) { try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Reset payments" } }
            }
        }
    }

    @Test("Tapping Reset resets a tripped breaker, and the row offers Trip")
    func reset() async throws {
        let payments = CircuitBreaker("payments")
        let client = FlagClient(vendors: [])
        client.trip(payments)
        let sut = CircuitBreakersView(
            breakers: [payments],
            state: { client.state(of: $0) },
            onTrip: { client.trip($0) },
            onReset: { client.reset($0) }
        )

        try await ViewHosting.host(sut) {
            try await sut.inspection.inspect { view in
                try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Reset payments" }.tap()
            }

            try await sut.inspection.inspect { view in
                #expect(client.state(of: payments) == .reset)
                #expect(throws: Never.self) { try view.find(ViewType.Button.self) { try $0.accessibilityLabel().string() == "Trip payments" } }
            }
        }
    }

    @Test("Reset All resets every breaker and is disabled once none is tripped")
    func resetAll() async throws {
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let client = FlagClient(vendors: [])
        client.trip(payments)
        client.trip(search)
        let sut = CircuitBreakersView(
            breakers: [payments, search],
            state: { client.state(of: $0) },
            onTrip: { client.trip($0) },
            onReset: { client.reset($0) }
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
                #expect(client.state(of: search) == .reset)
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
            onTrip: { client.trip($0) },
            onReset: { client.reset($0) }
        )

        try await ViewHosting.host(sut) {
            try await sut.inspection.inspect { view in
                client.trip(payments)
                try view.find(button: "Refresh").tap()
            }

            try await sut.inspection.inspect { view in
                #expect(throws: Never.self) { try view.find(text: "Tripped: its flags have their off values") }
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
            onTrip: { client.trip($0) },
            onReset: { client.reset($0) }
        )
        // Tripped after the view read its states in its initializer, before it appears.
        client.trip(payments)

        try await ViewHosting.host(sut) {
            try await sut.inspection.inspect { view in
                #expect(throws: Never.self) { try view.find(text: "Tripped: its flags have their off values") }
            }
        }
    }
}
#endif
