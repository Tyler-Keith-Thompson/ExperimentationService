#if canImport(Split)
import Afluent
import FeatureFlags
import Mockable

/// Split's Swift SDK as a ``SplitVendor`` uses it: each feature flag's treatment for the subject
/// of the latest start, where the latest load left the definitions, and the keys whose values
/// change.
///
/// `Container.splitService` gives one for each vendor. Tests register a mock.
@Mockable
public protocol SplitService: Sendable {
    /// Where the definitions stand after the latest load.
    var status: SplitVendor.Status { get }

    /// The key of each value a load changes, among the keys resolved so far, sorted within one
    /// load, from when an iterator is made. A load that switches context, or that starts or stops
    /// ``resolve(_:)`` answering, gives every key resolved so far as well. It ends when the
    /// service is released.
    var changes: AnyAsyncSequence<String> { get }

    /// The SDK's answer for `key`, for the context of the latest
    /// ``updateContext(_:configuration:events:)``: a feature flag's treatment as text, or for
    /// `name.config`, the configuration the treatment of `name` carries; `nil` for the SDK's
    /// `control` treatment.
    ///
    /// - Parameter key: A feature flag's name, or a name and `.config`.
    /// - Returns: The value, or `nil`.
    /// - Throws: `VendorError.notReady` when ``status`` is ``SplitVendor/Status/notLoaded``, and
    ///   `VendorError.failed` when it is ``SplitVendor/Status/failed(_:)``.
    func resolve(_ key: String) throws(VendorError) -> FlagValue?

    /// A unit of work that makes an SDK client for `context`, waits for its definitions, and makes
    /// it the one that answers.
    ///
    /// - Parameters:
    ///   - context: Who the feature flags are evaluated for.
    ///   - configuration: The Split environment, the SDK's cache, and how long the client may take
    ///     to get ready.
    ///   - events: Called from inside the load as it begins and ends. Work that throws without
    ///     loading, as for a context Split can't take, or when its caller was cancelled before it
    ///     began, calls neither.
    /// - Returns: The work. Nothing changes until it runs; it ends when the client is ready, and
    ///   throws ``SplitVendor/Failure`` when the load fails, which ``status`` reports too.
    func updateContext(
        _ context: EvaluationContext,
        configuration: SplitConfiguration,
        events: SplitVendor.LoadEvents
    ) -> any AsynchronousUnitOfWork<Void>

    /// A unit of work that loads the definitions again, for the context of the latest
    /// ``updateContext(_:configuration:events:)``, and does nothing before there is one.
    ///
    /// - Parameter configuration: The Split environment, the SDK's cache, and how long the client
    ///   may take to get ready.
    /// - Returns: The work. Nothing changes until it runs; it throws as
    ///   ``updateContext(_:configuration:events:)``'s does.
    func refresh(configuration: SplitConfiguration) -> any AsynchronousUnitOfWork<Void>
}
#endif
