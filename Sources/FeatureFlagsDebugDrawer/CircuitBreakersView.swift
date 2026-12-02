#if canImport(SwiftUI)
import DebugDrawer
import FeatureFlags
import SwiftUI

/// The circuit breakers, each reset or tripped and by which sources, with a button that trips or
/// resets it by an override, then Refresh and Reset All.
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
                        if row.isOverridden {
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
                .disabled(!states.contains { $0.sources.contains(.override) })
                .accessibilityHint("Resets every breaker's override; other sources keep their trips")
            }
        }
        .onAppear(perform: refresh)
        .onReceive(inspection.notice) { inspection.visit(self, $0) }
    }

    private func refresh() {
        states = breakers.map(state)
    }
}

/// One breaker: its name, what tripped it, and the button that trips or resets its override.
private struct CircuitBreakerRow: View {
    let row: CircuitBreakerList.Row
    let onToggle: () -> Void

    var body: some View {
        DebugDrawerRow(row.breaker.name) {
            Text(row.status)
                .debugDrawerForegroundStyle(row.isTripped ? .error : .secondary)
        } accessory: {
            // The labels say "override" because the button acts by that source alone: Reset leaves
            // a trip by any other source in place, which its hint names.
            Button(row.isOverridden ? "Reset" : "Trip", action: onToggle)
                .debugDrawerButtonStyle(row.isOverridden ? .secondary : .destructive)
                .accessibilityLabel(
                    row.isOverridden
                        ? "Remove the override on \(row.breaker.name)"
                        : "Trip \(row.breaker.name) by override"
                )
                .accessibilityHint(row.toggleHint)
        }
    }
}

/// What the list shows: no breakers, or each breaker with its state.
enum CircuitBreakerList: Equatable {
    /// One breaker and the sources that tripped it.
    struct Row: Identifiable, Equatable {
        let breaker: CircuitBreaker
        let sources: Set<CircuitBreaker.Source>

        var id: String {
            breaker.name
        }

        /// Whether any source has the breaker tripped.
        var isTripped: Bool {
            !sources.isEmpty
        }

        /// Whether an override, the source the list's button trips and resets, has it tripped.
        var isOverridden: Bool {
            sources.contains(.override)
        }

        /// What the row says: reset, or tripped by its sources in declaration order.
        var status: String {
            guard isTripped else {
                return "Reset: its flags resolve as usual"
            }
            return "Tripped by \(Self.names(of: sources)): its flags have their off values"
        }

        /// What the button's hint says: on Reset, the sources that keep the breaker tripped once
        /// its override is gone, else nothing.
        var toggleHint: String {
            let others = sources.subtracting([.override])
            guard isOverridden && !others.isEmpty else {
                return ""
            }
            return "Stays tripped by \(Self.names(of: others))"
        }

        /// `sources` named in the order they are declared, as an English list.
        private static func names(of sources: Set<CircuitBreaker.Source>) -> String {
            // The sentences around the list are English, so the list is too, whatever the
            // device's locale: another locale would join the names with its own word for "and".
            let names = CircuitBreaker.Source.allCases.filter(sources.contains).map(\.displayName)
            return names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        }
    }

    case noBreakers
    case breakers([Row])

    init(breakers: [CircuitBreaker], states: [CircuitBreaker.State]) {
        let rows = zip(breakers, states).map { Row(breaker: $0, sources: $1.sources) }
        self = rows.isEmpty ? .noBreakers : .breakers(rows)
    }
}

extension CircuitBreaker.Source {
    /// How a row names the source.
    fileprivate var displayName: String {
        switch self {
        case .code: "app code"
        case .override: "an override"
        case .vendor: "its vendor flag"
        case .healthCheck: "its health check"
        }
    }
}
#endif
