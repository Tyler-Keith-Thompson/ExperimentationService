#if canImport(LaunchDarkly)
import Afluent
import LaunchDarkly
import Mockable

/// LaunchDarkly's Swift SDK as a ``LaunchDarklyVendor`` uses it: each flag's value for the current
/// context, the keys of flags that change, and the context the SDK evaluates for.
///
/// `Container.launchDarklyService` gives one for each vendor. Tests register a mock.
@Mockable
public protocol LaunchDarklyService: Sendable {
    /// The value LaunchDarkly evaluated the flag `key` to for the current context; `.null` when the
    /// SDK has no such flag, or hasn't started.
    ///
    /// - Parameter key: The flag's key.
    /// - Returns: The flag's value, as the SDK's `jsonVariation(forKey:defaultValue:)` gives it.
    func variation(forKey key: String) -> LDValue

    /// The key of each flag whose value changes, sorted within one update, from when an iterator is
    /// made. It ends when the service is released.
    var changes: AnyAsyncSequence<String> { get }

    /// A unit of work that switches the SDK to `context`, starting the SDK with `configuration` the
    /// first time, and ends when the context's flags have arrived.
    ///
    /// - Parameters:
    ///   - context: Who and what flags are evaluated for.
    ///   - configuration: The LaunchDarkly environment the SDK starts with, and how long starting,
    ///     or switching context, waits for the flags.
    /// - Returns: The work. Nothing changes until it runs; it throws ``LaunchDarklyStartError``
    ///   when the flags don't arrive.
    func identify(_ context: LDContext, configuration: LaunchDarklyConfiguration) -> any AsynchronousUnitOfWork<Void>
}
#endif
