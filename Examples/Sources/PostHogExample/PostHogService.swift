#if canImport(PostHog)
import Afluent
import FeatureFlags
import Mockable

/// PostHog's Swift SDK as a ``PostHogVendor`` uses it: each flag's value and payload for the
/// current person, where the latest load left them, the keys of flags that change, and the person
/// the SDK evaluates for.
///
/// `Container.postHogService` gives one for each vendor. Tests register a mock.
@Mockable
public protocol PostHogService: Sendable {
    /// Where the flags stand after the latest
    /// ``identify(distinctId:personProperties:configuration:)``.
    var status: PostHogVendor.Status { get }

    /// The key of each flag whose value or payload a load adds, changes or removes, sorted within
    /// one load, from when an iterator is made. It ends when the service is released.
    var changes: AnyAsyncSequence<String> { get }

    /// The flag `key`'s value as the SDK holds it: a multivariate flag's variant as text, any other
    /// flag as whether it is enabled; `nil` when the SDK has no such flag.
    ///
    /// The SDK captures a `$feature_flag_called` event for the read, as its own getters do, which
    /// PostHog's experiments count as exposure.
    ///
    /// - Parameter key: The flag's key.
    /// - Returns: The flag's value, or `nil`.
    func value(forKey key: String) -> FlagValue?

    /// The flag `key`'s JSON payload as the SDK holds it, or `nil` when the SDK has no such flag,
    /// or the flag has no payload.
    ///
    /// - Parameter key: The flag's key.
    /// - Returns: The payload, or `nil`.
    func payload(forKey key: String) -> FlagValue?

    /// A unit of work that switches the SDK to the person `distinctId` with `personProperties`,
    /// then loads their flags.
    ///
    /// - Parameters:
    ///   - distinctId: The person PostHog targets and buckets by, or `nil` for an anonymous one.
    ///   - personProperties: The person properties flags are evaluated with, by name.
    ///   - configuration: The PostHog project and where PostHog is, which the first identify makes
    ///     the SDK's instance for.
    /// - Returns: The work. Nothing changes until it runs; it ends when the flags have loaded, and
    ///   throws ``PostHogVendor/Failure`` when the load fails, which ``status`` reports too.
    func identify(
        distinctId: String?,
        personProperties: [String: FlagValue],
        configuration: PostHogConfiguration
    ) -> any AsynchronousUnitOfWork<Void>
}
#endif
