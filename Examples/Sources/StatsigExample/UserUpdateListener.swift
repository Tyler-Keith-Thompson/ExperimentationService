#if canImport(Statsig)
import Foundation
import Statsig

// The SDK takes its listeners as `@objc` delegates and holds them weakly, so the service keeps
// this one for as long as it listens. The SDK calls it on the main thread.

/// Calls a closure each time the SDK finishes loading a user's values, whether or not the load
/// succeeded.
final class UserUpdateListener: NSObject, StatsigListening {
    private let onUpdate: () -> Void

    /// A listener that calls `onUpdate` after each load.
    init(onUpdate: @escaping () -> Void) {
        self.onUpdate = onUpdate
    }

    func onUserUpdatedWithResult(_ error: StatsigClientError?) {
        onUpdate()
    }
}
#endif
