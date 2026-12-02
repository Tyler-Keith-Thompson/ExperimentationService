#if canImport(Statsig)
import Afluent
import FeatureFlags
import Mockable
import Statsig

/// Statsig's Swift SDK as a ``StatsigVendor`` uses it: each key's value for the current user,
/// where the latest load left them, the keys whose values change, and the user the SDK evaluates
/// for.
///
/// `Container.statsigService` gives one for each vendor. Tests register a mock.
@Mockable
public protocol StatsigService: Sendable {
    /// Where the values stand after the latest load.
    var status: StatsigVendor.Status { get }

    /// The key of each value a load changes, among the keys resolved so far, sorted within one
    /// load, from when an iterator is made. A load that switches users, or that starts or stops
    /// ``resolve(_:)`` answering, gives every key resolved so far as well. It ends when the
    /// service is released.
    var changes: AnyAsyncSequence<String> { get }

    /// The value Statsig holds for `key`: a gate's pass as a Boolean, a dynamic config's or
    /// experiment's parameters as a structure, or, for `name.parameter`, that parameter of the
    /// dynamic config or experiment `name`; `nil` when it holds none.
    ///
    /// The SDK logs an exposure for the gate, config or experiment that answers, which Statsig's
    /// experiments count.
    ///
    /// - Parameter key: The key.
    /// - Returns: The value, or `nil`.
    /// - Throws: `VendorError.notReady` when ``status`` is ``StatsigVendor/Status/notLoaded``, and
    ///   `VendorError.failed` when it is ``StatsigVendor/Status/failed(_:)``.
    func resolve(_ key: String) throws(VendorError) -> FlagValue?

    /// A unit of work that switches the SDK to `user`, then loads their values.
    ///
    /// - Parameters:
    ///   - user: The user Statsig evaluates for.
    ///   - configuration: The Statsig project, which the first load makes the SDK's client for.
    ///   - events: Called from inside the load as it begins and ends. Work cancelled before its
    ///     load is queued calls neither; work cancelled once its load is queued calls both, then
    ///     throws `CancellationError`.
    /// - Returns: The work. Nothing changes until it runs; it ends when the values have loaded, and
    ///   throws ``StatsigVendor/Failure`` when the load fails, which ``status`` reports too.
    func updateUser(
        _ user: StatsigUser,
        configuration: StatsigConfiguration,
        events: StatsigVendor.LoadEvents
    ) -> any AsynchronousUnitOfWork<Void>

    /// A unit of work that loads the current user's values again.
    ///
    /// - Parameter configuration: The Statsig project, which the first load makes the SDK's client
    ///   for.
    /// - Returns: The work. Nothing changes until it runs; it throws as
    ///   ``updateUser(_:configuration:events:)``'s does.
    func refresh(configuration: StatsigConfiguration) -> any AsynchronousUnitOfWork<Void>
}
#endif
