#if canImport(SwiftUI)
import SwiftUI

/// The screen every example app shows, for one state: whether the new checkout is on, off or shut
/// off by the payments breaker, the checkout layout the experiment assigns, and, where there is a
/// debug drawer to open, a button that opens it.
public struct ExampleView: View {
    private let state: ExampleViewState
    private let openDebugDrawer: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A screen showing `state`.
    ///
    /// - Parameters:
    ///   - state: What the screen shows.
    ///   - openDebugDrawer: What the Open Debug Drawer button does, or `nil` to leave out the
    ///     button and its footer, as where the drawer has no plugins to show.
    public init(state: ExampleViewState, openDebugDrawer: (() -> Void)?) {
        self.state = state
        self.openDebugDrawer = openDebugDrawer
    }

    public var body: some View {
        List {
            switch state {
            case .loading:
                ProgressView("Reading flags")
            case .ready(let newCheckout, let checkoutLayout):
                Section("Checkout") {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(newCheckout.title, systemImage: newCheckout.systemImage)
                            .font(.headline)
                        Text(newCheckout.reason)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Section("Checkout layout") {
                    Text(checkoutLayout.title)
                }
            case .failed:
                Label("The flags stopped updating", systemImage: "exclamationmark.triangle")
            }
            if let openDebugDrawer {
                Section {
                    Button("Open Debug Drawer", systemImage: "ladybug", action: openDebugDrawer)
                        .accessibilityHint("Override the flag and the experiment, or trip the payments breaker")
                } footer: {
                    Text("Override the new checkout or the checkout layout, or trip the payments breaker, and this screen follows.")
                }
            }
        }
        .animation(reduceMotion ? nil : .default, value: state)
    }
}

extension ExampleViewState.NewCheckout {
    /// What the screen calls the checkout it shows.
    fileprivate var title: String {
        switch self {
        case .on: "New checkout"
        case .off, .shutOff: "Classic checkout"
        }
    }

    /// Why the screen shows that checkout.
    fileprivate var reason: String {
        switch self {
        case .on: "The new checkout flag is on."
        case .off: "The new checkout flag is off."
        case .shutOff: "The payments breaker is tripped, so the new checkout is shut off."
        }
    }

    /// The symbol beside the checkout's name.
    fileprivate var systemImage: String {
        switch self {
        case .on: "cart.badge.plus"
        case .off: "cart"
        case .shutOff: "bolt.slash"
        }
    }
}

extension CheckoutLayout {
    /// What the screen calls the layout.
    fileprivate var title: String {
        switch self {
        case .control: "Standard"
        case .singlePage: "Single page"
        case .stepped: "Stepped"
        }
    }
}
#endif
