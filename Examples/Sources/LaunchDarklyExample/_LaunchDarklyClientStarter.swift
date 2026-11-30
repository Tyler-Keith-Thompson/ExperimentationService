#if canImport(LaunchDarkly)
import DependencyInjection
import Foundation
import LaunchDarkly

/// Starts the SDK's client with LaunchDarkly's own servers.
struct _LaunchDarklyClientStarter: LaunchDarklyClientStarter {
    func start(config: LDConfig, context: LDContext, startWaitSeconds: TimeInterval, completion: @escaping @Sendable (Bool) -> Void) {
        LDClient.start(config: config, context: context, startWaitSeconds: startWaitSeconds, completion: completion)
    }
}

extension Container {
    // Internal, and a seam at all, only because the SDK offers no public way to stand in for
    // LaunchDarkly's servers: its tests hand its internal start a service factory, so this module's
    // tests start the client through here (LaunchDarklyClientStarter.swift says more).
    /// How an ``_LaunchDarklyService`` starts the SDK's client; by default with LaunchDarkly's
    /// servers.
    ///
    /// Unique: it holds nothing, as the SDK keeps its one client itself. A test that opts into the
    /// SDK's client with `Container.launchDarklyService.useProduction()` inside `withTestContainer`
    /// must register this factory, or it crashes as unregistered.
    static let launchDarklyClientStarter = Factory {
        _LaunchDarklyClientStarter() as any LaunchDarklyClientStarter
    }
}
#endif
