import DebugDrawer
import DebugDrawerFeatureFlagsPlugin
import ExampleViews
import FeatureFlags
import FeatureFlagsDebugDrawer
import SwiftUI

/// The Apple example app, one source for every Apple platform: the composition root, which makes
/// the flag client, installs the debug drawer's plugins over it, and hands the screen its states.
@main
struct ExampleApp: App {
    // Without its bundled document, the client has no vendor, so every flag has its default value.
    private let client = (try? FlagClient.example()) ?? FlagClient(vendors: [])

    init() {
        // Before the screen reads a flag, so the overrides the drawer stored at the last launch
        // apply from the first read. Release builds install nothing: DebugDrawer's calls are
        // stand-ins there. Each list names one flag, experiment or breaker once, so neither
        // factory throws.
        if let provider = try? FlagClientProvider.example(client: client) {
            DebugDrawer.shared.installFeatureFlags(provider: provider)
        }
        if let breakers = try? CircuitBreakersPlugin.example(client: client) {
            DebugDrawer.shared.registerGlobal(breakers)
        }
    }

    var body: some Scene {
        WindowGroup {
            // The drawer binds no gesture or key, so the screen's button opens it on every
            // platform.
            ExampleScreen(states: client.exampleViewStates(), openDebugDrawer: openDebugDrawer)
                .debugDrawer()
        }
        #if !os(watchOS)
        .commands {
            if let openDebugDrawer {
                CommandMenu("Debug") {
                    Button("Toggle Debug Drawer", action: openDebugDrawer)
                        .keyboardShortcut("d", modifiers: .control)
                }
            }
        }
        #endif
    }

    /// What opens the drawer, or `nil` while it has no plugins, as in release builds: DebugDrawer's
    /// calls are stand-ins there and `hasPlugins` is always false, so the screen draws no button
    /// and the app no Debug menu that would open nothing.
    private var openDebugDrawer: (() -> Void)? {
        DebugDrawer.shared.hasPlugins ? { DebugDrawer.shared.toggle() } : nil
    }
}
