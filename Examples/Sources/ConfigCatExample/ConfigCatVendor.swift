#if canImport(ConfigCat)
import Afluent
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
import Synchronization

// A class, as the other example vendors are: every holder of the vendor sees one SDK client. It
// keeps no copy of the config; `resolve` evaluates from the SDK's, and `changes` is the service's,
// fed by the SDK's config-changed hook.
//
// ConfigCat's SDK evaluates targeting rules and percentage options on the device, so unlike the
// other example vendors this one evaluates for the context `resolve` is given. An empty context,
// which a FlagClient passes when its caller names none, stands for the context of the latest
// start, so an app can set its user once, as it does with the other vendors.
//
// It refreshes on `Container.configCatClock` rather than with the SDK's auto polling, whose
// DispatchSourceTimer no test can advance. Each refresh waits until the latest load is
// `refreshInterval` old, so a start resets the wait, and a test that has seen a load finish can
// advance the clock past the deadline whether or not `run()` is sleeping yet. While a load runs,
// or before the first has ended, `run()` waits for the loads to settle rather than for a deadline,
// so a start that is still loading when the deadline passes refreshes the config itself, and a
// clock that doesn't wait can't spin the loop.

/// A vendor that answers from ConfigCat's feature flags and settings, through ConfigCat's Swift
/// SDK.
///
/// The SDK downloads the config and evaluates its targeting rules and percentage options on the
/// device, for the context each resolve names. ``start(for:)`` downloads the config and sets the
/// context an empty one stands for; ``run()`` keeps the config fresh.
///
/// ```swift
/// let vendor = ConfigCatVendor(configuration: try ConfigCatConfiguration(sdkKey: settings.configCatSDKKey))
/// let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
/// try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
/// let refreshing = Task { await vendor.run() }
/// ```
///
/// A key names a setting: a feature flag answers with a Boolean, and a text, whole number or
/// decimal setting with its value. A key the config doesn't have answers `nil`, so the client asks
/// its next vendor.
///
/// Until a start's download succeeds, and after a failed one while the SDK holds no config,
/// resolving throws `VendorError`, so a `FlagClient` gives the flag its default value with an
/// error reason; ``status`` says why.
///
/// The SDK keeps one client per SDK key, process-wide. The vendor makes the client for its key at
/// its first load and closes it when released. While a client it didn't make holds the key, such as
/// another vendor's not yet released, its loads fail with ``Failure/sdkKeyInUse`` and leave that
/// client alone; it makes its own at the first load after that one is released. So release a vendor
/// before making its replacement, or start the replacement again once it is, and don't use the
/// SDK's client for that key elsewhere.
public final class ConfigCatVendor: Vendor {
    @ConstructorInjected(Container.configCatClock) private var clock: AnyClock<Duration>
    @ConstructorInjected(Container.configCatService) private var service: any ConfigCatService
    private let configuration: ConfigCatConfiguration
    private let schedule = Mutex(RefreshSchedule())

    /// The name evaluations give as the source of the vendor's answers.
    public let name: String

    /// Where the vendor's config stands after its latest load.
    public var status: Status {
        service.status
    }

    /// The key of each value a load changes, among the keys resolved so far, in any context they
    /// were resolved in, sorted within one load, from when an iterator is made. A download that
    /// finds the config unchanged gives nothing. A start, and a load that starts or stops the
    /// vendor answering, gives every key resolved so far as well. It ends when the vendor is
    /// released.
    public var changes: AnyAsyncSequence<String> {
        service.changes
    }

    /// A vendor for the ConfigCat config `configuration` names, reading the SDK through the
    /// service `Container.configCatService` gives.
    ///
    /// Resolving throws `VendorError` until a download succeeds: run ``start(for:)``.
    ///
    /// - Parameters:
    ///   - configuration: The ConfigCat config, and how often to refresh it.
    ///   - name: The name evaluations give as the source of the vendor's answers.
    public init(configuration: ConfigCatConfiguration, name: String = "ConfigCatVendor") {
        self.configuration = configuration
        self.name = name
    }

    /// The value of the setting `key` for `context`, evaluated by the SDK from the config it
    /// holds: a feature flag's Boolean, or a setting's text, whole number or decimal; `nil` when
    /// the config has no such setting.
    ///
    /// The context becomes a ConfigCat user as ``start(for:)`` describes. An empty context stands
    /// for the context of the latest start.
    ///
    /// - Throws: `VendorError.notReady` when ``status`` is ``Status/notLoaded``, and
    ///   `VendorError.failed` when it is ``Status/failed(_:)``.
    /// - Complexity: O(*n*) in the number of settings, plus the SDK's evaluation of the setting.
    public func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue? {
        try service.resolve(key, in: context)
    }

    /// A unit of work that makes `context` the one an empty context stands for, then downloads
    /// the config.
    ///
    /// The context's targeting key is the ConfigCat user's identifier, which percentage options
    /// bucket by. The text attributes `email` and `country` fill the user's fields of those names.
    /// Every other attribute is a custom attribute: text and numbers as they are, a Boolean as
    /// `"true"` or `"false"`, a list of text as a list, and any other list or structure as its
    /// JSON text; a null is left out. An empty context evaluates with no user, which no targeting
    /// rule or percentage option matches. Run it again to switch context. Nothing changes until the
    /// work runs.
    ///
    /// - Parameter context: Who and what settings resolved in an empty context are evaluated for.
    /// - Returns: The work. It ends when the download does, and throws ``Failure`` when it fails,
    ///   which ``status`` reports too.
    public func start(for context: EvaluationContext) -> some AsynchronousUnitOfWork<Void> {
        let service = service
        let configuration = configuration
        // The service calls these from inside the load, so a start whose load never runs, as when
        // its caller was cancelled first, leaves run()'s schedule as it was.
        let events = LoadEvents(
            began: { [self] in schedule.withLock { $0.begin() } },
            ended: { [self] in recordLoadEnded() }
        )
        return DeferredTask {
            try await service.updateContext(context, configuration: configuration, events: events).execute()
        }
    }

    /// Downloads the config again each time it is the configuration's `refreshInterval` old,
    /// until the task running it is cancelled.
    ///
    /// The wait counts from the end of the latest load, a start's included. Before the first load
    /// has ended, and while a load runs, it waits for the loads to end instead, so nothing
    /// refreshes before the first start, and a start still loading when the config comes of age
    /// refreshes it itself. A refresh asks for the config only if it changed, and its failure is
    /// reported through ``status`` and doesn't end the refreshes.
    ///
    /// The task running this holds the vendor, so the vendor isn't released, and its SDK client
    /// isn't closed, until that task is cancelled. Cancel it when you are done with the vendor.
    public func run() async {
        let clock = clock
        let configuration = configuration
        let interval = configuration.refreshInterval
        while true {
            do {
                switch schedule.withLock({ $0.wait(interval: interval) }) {
                case .deadline(let deadline):
                    try await clock.sleep(until: deadline)
                case .settled(let settled):
                    // A sequence over the subject, as cancelling its wait ends only this wait,
                    // where cancelling `execute()` would complete the subject for everyone.
                    for try await _ in settled.toAsyncSequence() {}
                    continue
                }
            } catch {
                return
            }
            // A load may have begun or ended while this slept, which moves the deadline on.
            let now = clock.now
            guard schedule.withLock({ $0.beginIfDue(at: now, interval: interval) }) else {
                continue
            }
            // The refresh began with the check above, under the same lock, so it ends here whether
            // or not its load ran; only a cancelled run() skips the load, and that ends the loop.
            _ = try? await service.refresh(configuration: configuration).execute()
            recordLoadEnded()
        }
    }

    private func recordLoadEnded() {
        let now = clock.now
        let settled = schedule.withLock { $0.end(at: now) }
        try? settled?.send()
    }
}
#endif
