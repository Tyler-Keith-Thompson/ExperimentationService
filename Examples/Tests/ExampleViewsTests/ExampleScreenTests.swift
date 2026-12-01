// The tests run on the Mac; Linux builds the views empty, without SwiftUI.
// Each test hosts the screen over a client of its own. No test sleeps: the screen asks for its next
// state only after it has shown the one before, so each request the states see is the test's cue to
// inspect.
#if os(macOS)
import Afluent
import FeatureFlags
import SwiftUI
import Testing
import ViewInspector
@testable import ExampleViews

@MainActor
@Suite("ExampleScreen", .serialized, .timeLimit(.minutes(1)))
struct ExampleScreenTests {
    @Test("The screen shows loading, then the client's first state, then the state an override makes")
    func followsStates() async throws {
        let client = try FlagClient.example()
        let (requests, requested) = AsyncStream<Void>.makeStream()
        // Holds back the first state until the test has seen the screen loading.
        let firstStateReleased = SingleValueSubject<Void>()
        let states = client.exampleViewStates()
            .handleEvents(receiveNext: {
                requested.yield()
                try await firstStateReleased.execute()
            })
            .eraseToAnyAsyncSequence()
        let sut = ExampleScreen(states: states, openDebugDrawer: nil)
        var nextRequest = requests.makeAsyncIterator()

        try await ViewHosting.host(sut) {
            await nextRequest.next(isolation: #isolation)
            try await sut.inspection.inspect { view in
                #expect(throws: Never.self) { try view.find(text: "Reading flags") }
            }

            try firstStateReleased.send()
            await nextRequest.next(isolation: #isolation)
            try await sut.inspection.inspect { view in
                #expect(throws: Never.self) { try view.find(text: "New checkout") }
                #expect(throws: Never.self) { try view.find(text: "Single page") }
            }

            try client.setOverride(.bool(false), for: .newCheckout)
            await nextRequest.next(isolation: #isolation)
            try await sut.inspection.inspect { view in
                #expect(throws: Never.self) { try view.find(text: "Classic checkout") }
                #expect(throws: Never.self) { try view.find(text: "The new checkout flag is off.") }
            }
        }
    }
}
#endif
