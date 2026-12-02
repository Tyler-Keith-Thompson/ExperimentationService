// The tests run on the Mac; Linux builds this target empty, without the view-test packages.
#if os(macOS)
import AppKit
import DebugDrawer
import DebugDrawerFeatureFlagsPlugin
import FeatureFlags
import FeatureFlagsDebugDrawer
import Foundation
import SnapshotTesting
import SwiftUI
import Testing

// The plugins draw AppKit-backed controls (switches, text fields), which ImageRenderer draws as
// placeholders, so the test hosts them in a window that is never shown and draws it into a bitmap
// at a fixed 2x scale, in the appearance the test asks for: the snapshot doesn't depend on the Mac's
// own appearance or display. macOS doesn't scale text with Dynamic Type, so the Mac pins light and
// dark only.
@MainActor
@Suite("Feature Flags and Circuit Breakers plugins: snapshots", .serialized, .timeLimit(.minutes(1)))
struct FlagClientPluginsSnapshotTests {
    private enum CheckoutLayout: String, Codable, CaseIterable, FlagValueConvertible {
        case control, singlePage, stepped
    }

    @Test(
        "An overridden flag, an experiment and a breaker tripped by an override and a health check, as the drawer shows them",
        arguments: [ColorScheme.light, .dark]
    )
    func overriddenFlagAndTrippedBreaker(colorScheme: ColorScheme) throws {
        let suite = "FlagClientPluginsSnapshotTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let payments = CircuitBreaker("payments")
        let search = CircuitBreaker("search")
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let greeting = FeatureFlags.FeatureFlag("greeting", default: "Hi")
        let checkoutLayout = Experiment("checkout-layout", control: CheckoutLayout.control)
        let client = FlagClient(vendor: StaticVendor(
            ["new-checkout": .bool(true), "greeting": .string("Hi"), "checkout-layout": .string("stepped")],
            name: "remote"
        ))
        client.trip(payments, by: .override)
        client.trip(payments, by: .healthCheck)
        let provider = try FlagClientProvider(client: client, entries: [
            .flag(newCheckout, title: "New checkout", detail: "The one-page payment sheet"),
            .flag(greeting, title: "Greeting"),
            .experiment(checkoutLayout, title: "Checkout layout")
        ])
        let storage = UserDefaultsFeatureFlagOverrideStorage(defaults: defaults)
        storage.setOverride(.string("Hello"), forKey: "greeting")
        let drawer = DebugDrawer(defaults: defaults)
        drawer.installFeatureFlags(provider: provider, storage: storage)
        drawer.registerGlobal(try CircuitBreakersPlugin(client: client, breakers: [payments, search]))
        defer {
            drawer.unregisterGlobal(id: "FeatureFlagsPlugin")
            drawer.unregisterGlobal(id: "FeatureFlagsDebugDrawer.CircuitBreakersPlugin")
        }
        let bodies = drawer.globalPlugins.filter { ["Feature Flags", "Circuit Breakers"].contains($0.title) }.map(\.body)
        let sut = VStack(alignment: .leading, spacing: 16) {
            ForEach(bodies.indices, id: \.self) { bodies[$0] }
        }
        let host = NSHostingView(rootView: sut
            .frame(width: 360, alignment: .leading)
            .padding()
            .background(.background))
        host.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width) * 2, pixelsHigh: Int(host.bounds.height) * 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: bitmap)

        let actual = NSImage(size: host.bounds.size)
        actual.addRepresentation(bitmap)

        #expect(bodies.count == 2)
        assertSnapshot(of: actual, as: .image(perceptualPrecision: 0.98), named: "\(colorScheme)")
    }
}
#endif
