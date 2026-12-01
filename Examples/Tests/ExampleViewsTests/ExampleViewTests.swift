// The tests run on the Mac; Linux builds the views empty, without SwiftUI.
// Each test builds the view for one state and inspects what it shows.
#if os(macOS)
import ExampleViews
import SwiftUI
import Testing
import ViewInspector

@MainActor
@Suite("ExampleView", .serialized)
struct ExampleViewTests {
    @Test("Loading shows that the flags are being read")
    func loading() throws {
        let sut = ExampleView(state: .loading) {}

        let view = try sut.inspect()

        #expect(throws: Never.self) { try view.find(text: "Reading flags") }
    }

    @Test("The new checkout on shows the new checkout and the assigned layout")
    func newCheckoutOn() throws {
        let sut = ExampleView(state: .ready(newCheckout: .on, checkoutLayout: .singlePage)) {}

        let view = try sut.inspect()

        #expect(throws: Never.self) { try view.find(text: "New checkout") }
        #expect(throws: Never.self) { try view.find(text: "The new checkout flag is on.") }
        #expect(throws: Never.self) { try view.find(text: "Single page") }
    }

    @Test("The new checkout off shows the classic checkout")
    func newCheckoutOff() throws {
        let sut = ExampleView(state: .ready(newCheckout: .off, checkoutLayout: .control)) {}

        let view = try sut.inspect()

        #expect(throws: Never.self) { try view.find(text: "Classic checkout") }
        #expect(throws: Never.self) { try view.find(text: "The new checkout flag is off.") }
        #expect(throws: Never.self) { try view.find(text: "Standard") }
    }

    @Test("The new checkout shut off says the payments breaker is tripped")
    func newCheckoutShutOff() throws {
        let sut = ExampleView(state: .ready(newCheckout: .shutOff, checkoutLayout: .stepped)) {}

        let view = try sut.inspect()

        #expect(throws: Never.self) { try view.find(text: "Classic checkout") }
        #expect(throws: Never.self) { try view.find(text: "The payments breaker is tripped, so the new checkout is shut off.") }
        #expect(throws: Never.self) { try view.find(text: "Stepped") }
    }

    @Test("Failed says the flags stopped updating")
    func failed() throws {
        let sut = ExampleView(state: .failed) {}

        let view = try sut.inspect()

        #expect(throws: Never.self) { try view.find(text: "The flags stopped updating") }
    }

    @Test("Open Debug Drawer calls the closure the screen was given, once")
    func openDebugDrawer() throws {
        var openCount = 0
        let sut = ExampleView(state: .loading) { openCount += 1 }
        let expected = 1

        try sut.inspect().find(button: "Open Debug Drawer").tap()

        #expect(openCount == expected)
    }

    @Test("No closure to open the drawer draws no drawer section: neither its button nor its footer")
    func noDebugDrawer() throws {
        let sut = ExampleView(state: .ready(newCheckout: .on, checkoutLayout: .singlePage), openDebugDrawer: nil)

        let view = try sut.inspect()

        #expect(throws: Never.self) { try view.find(text: "New checkout") }
        #expect(throws: InspectionError.self) { try view.find(button: "Open Debug Drawer") }
        #expect(throws: InspectionError.self) {
            try view.find(text: "Override the new checkout or the checkout layout, or trip the payments breaker, and this screen follows.")
        }
    }
}
#endif
