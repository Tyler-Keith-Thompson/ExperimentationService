#if canImport(SwiftUI)
import DebugDrawer
import FeatureFlags
import SwiftUI

/// The circuit breakers, each tripped or reset with a button that changes it, then Refresh and
/// Reset All.
struct CircuitBreakersView: View {
    let breakers: [CircuitBreaker]
    let state: (CircuitBreaker) -> CircuitBreaker.State
    let onTrip: (CircuitBreaker) -> Void
    let onReset: (CircuitBreaker) -> Void
    // Read from `state` rather than followed as a stream, as the Feature Flags plugin reads its
    // flags: as the list appears, after each change it makes, and on Refresh.
    @State private var states: [CircuitBreaker.State]
    // ViewInspector reads the view after it updates through this (its guide's "approach 2"): the one
    // hook production code carries for tests, since a SwiftUI view can't be inspected otherwise.
    let inspection = Inspection<Self>()

    init(
        breakers: [CircuitBreaker],
        state: @escaping (CircuitBreaker) -> CircuitBreaker.State,
        onTrip: @escaping (CircuitBreaker) -> Void,
        onReset: @escaping (CircuitBreaker) -> Void
    ) {
        self.breakers = breakers
        self.state = state
        self.onTrip = onTrip
        self.onReset = onReset
        _states = State(initialValue: breakers.map(state))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch CircuitBreakerList(breakers: breakers, states: states) {
            case .noBreakers:
                Text("No circuit breakers are listed")
                    .debugDrawerFont(.secondary)
                    .debugDrawerForegroundStyle(.secondary)
            case .breakers(let rows):
                ForEach(rows) { row in
                    CircuitBreakerRow(row: row) {
                        if row.isTripped {
                            onReset(row.breaker)
                        } else {
                            onTrip(row.breaker)
                        }
                        refresh()
                    }
                }
            }
            DebugDrawerActionRow {
                Button("Refresh", action: refresh)
                    .accessibilityHint("Reads every breaker's state again")
            } trailing: {
                Button("Reset All", role: .destructive) {
                    breakers.forEach(onReset)
                    refresh()
                }
                .debugDrawerButtonStyle(.destructive)
                .disabled(!states.contains(.tripped))
                .accessibilityHint("Resets every breaker, so the flags they guard resolve again")
            }
        }
        .onAppear(perform: refresh)
        .onReceive(inspection.notice) { inspection.visit(self, $0) }
    }

    private func refresh() {
        states = breakers.map(state)
    }
}

/// One breaker: its name, whether it is tripped, and the button that trips or resets it.
private struct CircuitBreakerRow: View {
    let row: CircuitBreakerList.Row
    let onToggle: () -> Void

    var body: some View {
        DebugDrawerRow(row.breaker.name) {
            Text(row.isTripped ? "Tripped: its flags have their off values" : "Reset: its flags resolve as usual")
                .debugDrawerForegroundStyle(row.isTripped ? .error : .secondary)
        } accessory: {
            Button(row.isTripped ? "Reset" : "Trip", action: onToggle)
                .debugDrawerButtonStyle(row.isTripped ? .secondary : .destructive)
                .accessibilityLabel("\(row.isTripped ? "Reset" : "Trip") \(row.breaker.name)")
        }
    }
}

/// What the list shows: no breakers, or each breaker with its state.
enum CircuitBreakerList: Equatable {
    /// One breaker and its state.
    struct Row: Identifiable, Equatable {
        let breaker: CircuitBreaker
        let isTripped: Bool

        var id: String {
            breaker.name
        }
    }

    case noBreakers
    case breakers([Row])

    init(breakers: [CircuitBreaker], states: [CircuitBreaker.State]) {
        let rows = zip(breakers, states).map { Row(breaker: $0, isTripped: $1 == .tripped) }
        self = rows.isEmpty ? .noBreakers : .breakers(rows)
    }
}
#endif
