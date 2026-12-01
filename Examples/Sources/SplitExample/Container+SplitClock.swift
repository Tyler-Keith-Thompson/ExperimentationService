#if canImport(Split)
import Clocks
import DependencyInjection

// The vendor refreshes, and times out its loads, on this clock rather than with the SDK's polling
// and ready timeout, whose timers no test can advance.
// Named after the module, as a library's factories are, so it can't collide with an app's
// `Container.clock`.
extension Container {
    /// The clock a ``SplitVendor`` refreshes and times out its loads on; a `ContinuousClock` by
    /// default.
    ///
    /// A vendor and its service each resolve it once, when they are made. Register another to
    /// control the refreshes, such as a `TestClock` that a test advances:
    ///
    /// ```swift
    /// let clock = TestClock()
    /// Container.splitClock.register { AnyClock(clock) }
    /// ```
    ///
    /// A test that makes a vendor inside `withTestContainer` must register this factory, or opt
    /// into the real clock with `Container.splitClock.useProduction()`, as resolving an
    /// unregistered factory in a test container is a fatal error.
    public static let splitClock = Factory { AnyClock(ContinuousClock()) }
}
#endif
