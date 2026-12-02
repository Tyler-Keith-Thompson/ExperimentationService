import Clocks
import DependencyInjection

// Named after the module rather than `clock`, as an application's own `Container.clock` would
// otherwise collide with it wherever both modules are imported.
extension Container {
    /// The clock an ``OFREPVendor`` keeps time on; a `ContinuousClock` by default.
    ///
    /// It times the polling interval, how old each context's evaluations are against its
    /// `maxAge`, and how long a server's `Retry-After` holds requests back. A vendor resolves it
    /// once, when it is made. Register another to control those times, such as a `TestClock` that
    /// a test advances:
    ///
    /// ```swift
    /// let clock = TestClock()
    /// Container.ofrepVendorClock.register { AnyClock(clock) }
    /// ```
    ///
    /// A test that makes a vendor inside `withTestContainer` must register this factory, or opt
    /// into the real clock with `Container.ofrepVendorClock.useProduction()`, as resolving an
    /// unregistered factory in a test container is a fatal error.
    public static let ofrepVendorClock = Factory { AnyClock(ContinuousClock()) }
}
