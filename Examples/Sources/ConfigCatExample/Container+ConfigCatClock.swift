#if canImport(ConfigCat)
import Clocks
import DependencyInjection

// The vendor refreshes on this clock rather than with the SDK's auto polling, whose
// DispatchSourceTimer no test can advance.
// Named after the module, as a library's factories are, so it can't collide with an app's
// `Container.clock`.
extension Container {
    /// The clock a ``ConfigCatVendor`` refreshes on; a `ContinuousClock` by default.
    ///
    /// A vendor resolves it once, when it is made. Register another to control the refreshes, such
    /// as a `TestClock` that a test advances:
    ///
    /// ```swift
    /// let clock = TestClock()
    /// Container.configCatClock.register { AnyClock(clock) }
    /// ```
    ///
    /// A test that makes a vendor inside `withTestContainer` must register this factory, or opt
    /// into the real clock with `Container.configCatClock.useProduction()`, as resolving an
    /// unregistered factory in a test container is a fatal error.
    public static let configCatClock = Factory { AnyClock(ContinuousClock()) }
}
#endif
