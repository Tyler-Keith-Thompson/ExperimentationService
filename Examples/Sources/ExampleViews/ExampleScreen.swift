#if canImport(SwiftUI)
import Afluent
import SwiftUI

/// The screen every example app shows, following a sequence of states: ``ExampleView`` for the
/// latest one, loading until the first arrives.
public struct ExampleScreen: View {
    private let states: AnyAsyncSequence<ExampleViewState>
    private let openDebugDrawer: (() -> Void)?
    @State private var state = ExampleViewState.loading
    // ViewInspector reads the view after it updates through this (its guide's "approach 2"): the
    // one hook production code carries for tests, since a SwiftUI view can't be inspected
    // otherwise.
    let inspection = Inspection<Self>()

    /// A screen showing each of `states` as it arrives.
    ///
    /// - Parameters:
    ///   - states: What the screen shows, in order, such as `FlagClient.exampleViewStates()`.
    ///   - openDebugDrawer: What the Open Debug Drawer button does, or `nil` to leave out the
    ///     button and its footer, as where the drawer has no plugins to show.
    public init(states: AnyAsyncSequence<ExampleViewState>, openDebugDrawer: (() -> Void)?) {
        self.states = states
        self.openDebugDrawer = openDebugDrawer
    }

    public var body: some View {
        ExampleView(state: state, openDebugDrawer: openDebugDrawer)
            .task {
                do {
                    for try await next in states {
                        state = next
                    }
                } catch {
                    // Only cancellation reaches here, as the screen goes away: the states end
                    // with .failed for any other failure.
                }
            }
            .onReceive(inspection.notice) { inspection.visit(self, $0) }
    }
}
#endif
