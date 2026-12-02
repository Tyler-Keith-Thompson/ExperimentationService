#if canImport(ConfigCat)
import Afluent
import FeatureFlags
import Mockable

/// ConfigCat's Swift SDK as a ``ConfigCatVendor`` uses it: each setting's value for a context,
/// where the latest download left the config, the keys whose values change, and the context an
/// empty one stands for.
///
/// `Container.configCatService` gives one for each vendor. Tests register a mock.
@Mockable
public protocol ConfigCatService: Sendable {
    /// Where the config stands after the latest load.
    var status: ConfigCatVendor.Status { get }

    /// The key of each value a load changes, among the keys resolved so far, in any context they
    /// were resolved in, sorted within one load, from when an iterator is made. A load that
    /// switches the start context, or that starts or stops ``resolve(_:in:)`` answering, gives
    /// every key resolved so far as well. It ends when the service is released.
    var changes: AnyAsyncSequence<String> { get }

    /// The value of the setting `key` for `context`, evaluated by the SDK from the config it holds;
    /// `nil` when the config has no such setting. An empty context stands for the context of the
    /// latest ``updateContext(_:configuration:events:)``.
    ///
    /// - Parameters:
    ///   - key: The setting's key.
    ///   - context: Who and what the setting is evaluated for.
    /// - Returns: The value, or `nil`.
    /// - Throws: `VendorError.notReady` when ``status`` is ``ConfigCatVendor/Status/notLoaded``, and
    ///   `VendorError.failed` when it is ``ConfigCatVendor/Status/failed(_:)``.
    func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue?

    /// A unit of work that makes `context` the one an empty context stands for, then downloads
    /// the config.
    ///
    /// - Parameters:
    ///   - context: Who and what settings resolved in an empty context are evaluated for.
    ///   - configuration: The ConfigCat config, which the first load makes the SDK's client for.
    ///   - events: Called from inside the load as it begins and ends. Work that throws without
    ///     loading, as when its caller was cancelled before it began, calls neither.
    /// - Returns: The work. Nothing changes until it runs; it ends when the download does, and
    ///   throws ``ConfigCatVendor/Failure`` when the download fails, which ``status`` reports too.
    func updateContext(
        _ context: EvaluationContext,
        configuration: ConfigCatConfiguration,
        events: ConfigCatVendor.LoadEvents
    ) -> any AsynchronousUnitOfWork<Void>

    /// A unit of work that downloads the config again, asking for it only if it changed.
    ///
    /// - Parameter configuration: The ConfigCat config, which the first load makes the SDK's
    ///   client for.
    /// - Returns: The work. Nothing changes until it runs; it throws as
    ///   ``updateContext(_:configuration:events:)``'s does.
    func refresh(configuration: ConfigCatConfiguration) -> any AsynchronousUnitOfWork<Void>
}
#endif
