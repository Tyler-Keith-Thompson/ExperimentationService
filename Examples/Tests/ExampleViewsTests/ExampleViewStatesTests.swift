// Each test is self-contained: it builds its own client and states its own expectations.
//
// No test sleeps. Each change is made after the states' first element arrives, and every element
// after that is read from the client as it is requested, so the next state is the one after the
// change.

import Afluent
import ExampleViews
import FeatureFlags
import Foundation
import JSONVendorModule
import Mockable
import Testing

@Suite("FlagClient.exampleViewStates()", .timeLimit(.minutes(1)))
struct ExampleViewStatesTests {
    private struct Disconnected: Error {}

    @Test("The bundled document turns the new checkout on and assigns the single-page layout")
    func bundledDocument() async throws {
        let sut = try FlagClient.example()
        let expected: ExampleViewState? = .ready(newCheckout: .on, checkoutLayout: .singlePage)
        var iterator = sut.exampleViewStates().makeAsyncIterator()

        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("Overriding the new checkout off shows the classic checkout")
    func overrideNewCheckout() async throws {
        let sut = try FlagClient.example()
        let expected: ExampleViewState? = .ready(newCheckout: .off, checkoutLayout: .singlePage)
        var iterator = sut.exampleViewStates().makeAsyncIterator()
        _ = try await iterator.next()

        try sut.setOverride(.bool(false), for: .newCheckout)
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("Overriding the checkout layout shows the overriding variant")
    func overrideCheckoutLayout() async throws {
        let sut = try FlagClient.example()
        let expected: ExampleViewState? = .ready(newCheckout: .on, checkoutLayout: .stepped)
        var iterator = sut.exampleViewStates().makeAsyncIterator()
        _ = try await iterator.next()

        try sut.setOverride(.string("stepped"), for: Experiment.checkoutLayout.flag)
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("Tripping the payments breaker shuts the new checkout off, and resetting it turns it back on")
    func tripAndReset() async throws {
        let sut = try FlagClient.example()
        let expectedTripped: ExampleViewState? = .ready(newCheckout: .shutOff, checkoutLayout: .singlePage)
        let expectedReset: ExampleViewState? = .ready(newCheckout: .on, checkoutLayout: .singlePage)
        var iterator = sut.exampleViewStates().makeAsyncIterator()
        _ = try await iterator.next()

        sut.trip(.payments)
        let actualTripped = try await iterator.next()
        sut.reset(.payments)
        let actualReset = try await iterator.next()

        #expect(actualTripped == expectedTripped)
        #expect(actualReset == expectedReset)
    }

    @Test("A tripped breaker shuts the new checkout off even while its override turns it on")
    func breakerBeatsOverride() async throws {
        let sut = try FlagClient.example()
        try sut.setOverride(.bool(true), for: .newCheckout)
        sut.trip(.payments)
        let expected: ExampleViewState? = .ready(newCheckout: .shutOff, checkoutLayout: .singlePage)
        var iterator = sut.exampleViewStates().makeAsyncIterator()

        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("Tripping the breaker while the new checkout is already off still shows it shut off")
    func tripWhileOff() async throws {
        let sut = try FlagClient.example()
        try sut.setOverride(.bool(false), for: .newCheckout)
        let expectedOff: ExampleViewState? = .ready(newCheckout: .off, checkoutLayout: .singlePage)
        let expectedShutOff: ExampleViewState? = .ready(newCheckout: .shutOff, checkoutLayout: .singlePage)
        var iterator = sut.exampleViewStates().makeAsyncIterator()

        let actualOff = try await iterator.next()
        sut.trip(.payments)
        let actualShutOff = try await iterator.next()

        #expect(actualOff == expectedOff)
        #expect(actualShutOff == expectedShutOff)
    }

    @Test("A document the vendor reloads changes the state")
    func reload() async throws {
        let vendor = try JSONVendor(Data(#"{"new-checkout": true, "checkout-layout": "singlePage"}"#.utf8))
        let sut = FlagClient(vendor: vendor)
        let expected: ExampleViewState? = .ready(newCheckout: .off, checkoutLayout: .control)
        var iterator = sut.exampleViewStates().makeAsyncIterator()
        _ = try await iterator.next()

        try vendor.reload(Data(#"{"new-checkout": false}"#.utf8))
        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("A vendor that answers nothing gives the flag's and the experiment's defaults")
    func noAnswers() async throws {
        let sut = FlagClient(vendor: try JSONVendor(Data("{}".utf8)))
        let expected: ExampleViewState? = .ready(newCheckout: .off, checkoutLayout: .control)
        var iterator = sut.exampleViewStates().makeAsyncIterator()

        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("A layout no variant names gives the control variant")
    func unknownLayout() async throws {
        let sut = FlagClient(vendor: try JSONVendor(Data(#"{"new-checkout": true, "checkout-layout": "carousel"}"#.utf8)))
        let expected: ExampleViewState? = .ready(newCheckout: .on, checkoutLayout: .control)
        var iterator = sut.exampleViewStates().makeAsyncIterator()

        let actual = try await iterator.next()

        #expect(actual == expected)
    }

    @Test("A vendor whose changes fail ends the states with failed")
    func failingChanges() async throws {
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(Fail<String>(error: Disconnected()).eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(nil)
        let sut = FlagClient(vendor: vendor)
        let expected: ExampleViewState? = .failed
        var actual = [ExampleViewState]()

        for try await state in sut.exampleViewStates() {
            actual.append(state)
        }

        #expect(actual.last == expected)
    }
}
