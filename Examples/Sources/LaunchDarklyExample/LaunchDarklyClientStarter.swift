#if canImport(LaunchDarkly)
import Foundation
import LaunchDarkly
import Mockable

// The SDK builds its network, streaming and cache objects behind an internal factory that only its
// own tests can reach, and it fetches over a private static URLSession, so nothing public can stand
// in for LaunchDarkly's servers. Starting the client is the one place a test can hand the SDK
// that factory (through `@testable import LaunchDarkly`), so starting is this module's seam.

/// The SDK's `LDClient.start(config:context:startWaitSeconds:completion:)`, which
/// `Container.launchDarklyClientStarter` gives an ``_LaunchDarklyService`` to start the process's
/// client through.
@Mockable
protocol LaunchDarklyClientStarter: Sendable {
    /// Starts the SDK's client, the one `LDClient.get()` then gives, for `context`.
    ///
    /// - Parameters:
    ///   - config: The SDK's configuration.
    ///   - context: The context to evaluate flags for.
    ///   - startWaitSeconds: How long to wait for the flags before calling `completion` anyway.
    ///   - completion: Called once on the main queue: `true` when the wait ran out first.
    func start(config: LDConfig, context: LDContext, startWaitSeconds: TimeInterval, completion: @escaping @Sendable (Bool) -> Void)
}
#endif
