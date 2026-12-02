#if canImport(Split)
import Afluent
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
import Synchronization

// A class, as the other example vendors are: every holder of the vendor sees one SDK client. It
// keeps no copy of the definitions; `resolve` evaluates with the SDK's client, and `changes` is the
// service's, fed by each load's diff.
//
// It refreshes on `Container.splitClock` rather than with the SDK's polling, whose timers no test
// can advance. Each refresh waits until the latest load is `refreshInterval` old, so a start resets
// the wait, and a test that has seen a load finish can advance the clock past the deadline whether
// or not `run()` is sleeping yet. While a load runs, or before the first has ended, `run()` waits
// for the loads to settle rather than for a deadline, so a start that is still loading when the
// deadline passes refreshes the definitions itself, and a clock that doesn't wait can't spin the
// loop.

/// A vendor that answers from Split's feature flags (Harness Feature Management and
/// Experimentation), through Split's Swift SDK.
///
/// The SDK downloads the feature flag definitions and the segments of one key, and evaluates
/// treatments on the device. Its clients evaluate for one key each, so the vendor evaluates for the
/// context of the latest ``start(for:)`` and ignores the context `resolve` is given; ``run()``
/// keeps the definitions fresh.
///
/// ```swift
/// let vendor = SplitVendor(configuration: try SplitConfiguration(sdkKey: settings.splitSDKKey))
/// let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
/// try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
/// let refreshing = Task { await vendor.run() }
/// ```
///
/// A key names a feature flag, which answers with its treatment as text (`"on"`, `"off"`, or any
/// treatment the flag defines), or a feature flag and `.config`, which answers with the
/// configuration attached to that treatment, read from its JSON. A feature flag the SDK doesn't
/// hold gets the SDK's `control` treatment, which answers `nil`, so the client asks its next
/// vendor.
///
/// Until a start's load succeeds, and after a failed one with no client for its context, resolving
/// throws `VendorError`, so a `FlagClient` gives the flag its default value with an error reason;
/// ``status`` says why.
///
/// Each load makes an SDK client of its own, and the vendor destroys the one it replaces, and its
/// last when released. The SDK's requests go through a reverse proxy the vendor runs on the loopback
/// interface, which sends them through `Container.splitTransport`.
public final class SplitVendor: Vendor {
    @ConstructorInjected(Container.splitClock) private var clock: AnyClock<Duration>
    @ConstructorInjected(Container.splitService) private var service: any SplitService
    private let configuration: SplitConfiguration
    private let schedule = Mutex(RefreshSchedule())

    /// The name evaluations give as the source of the vendor's answers.
    public let name: String

    /// Where the vendor's definitions stand after its latest load.
    public var status: Status {
        service.status
    }

    /// The key of each value a load changes, among the keys resolved so far, sorted within one
    /// load, from when an iterator is made. A start, and a load that starts or stops the vendor
    /// answering, gives every key resolved so far as well. It ends when the vendor is released.
    public var changes: AnyAsyncSequence<String> {
        service.changes
    }

    /// A vendor for the Split environment `configuration` names, reading the SDK through the
    /// service `Container.splitService` gives.
    ///
    /// Resolving throws `VendorError` until a load succeeds: run ``start(for:)``.
    ///
    /// - Parameters:
    ///   - configuration: The Split environment, how often to refresh, and the SDK's cache.
    ///   - name: The name evaluations give as the source of the vendor's answers.
    public init(configuration: SplitConfiguration, name: String = "SplitVendor") {
        self.configuration = configuration
        self.name = name
    }

    /// The SDK's answer for `key`, for the context of the last ``start(for:)``: a feature flag's
    /// treatment as text, or for `name.config`, the configuration attached to the treatment of
    /// the feature flag `name`; `nil` for the SDK's `control` treatment, or a treatment with no
    /// configuration.
    ///
    /// The SDK records an impression for the feature flag, which Split's experiments count. The
    /// vendor evaluates for the context of its last start, so `context` is ignored.
    ///
    /// - Throws: `VendorError.notReady` when ``status`` is ``Status/notLoaded``, and
    ///   `VendorError.failed` when it is ``Status/failed(_:)``.
    /// - Complexity: The SDK's evaluation of the feature flag's conditions.
    public func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue? {
        try service.resolve(key)
    }

    /// A unit of work that makes an SDK client for `context`, waits until its definitions have
    /// loaded, and makes it the client that answers.
    ///
    /// The context's targeting key is Split's matching key, which whitelists and segments match,
    /// and a text `bucketingKey` attribute is its bucketing key, which percentage rollouts bucket
    /// by; with none, they bucket by the matching key. Every other attribute is an attribute
    /// Split's matchers read: text, whole numbers, decimals and Booleans as they are, a list of text
    /// as a list, and any other list or structure as its JSON text; a null is left out. Run it
    /// again to switch context. Nothing changes until the work runs.
    ///
    /// - Parameter context: Who feature flags are evaluated for.
    /// - Returns: The work. It ends when the definitions have loaded, and throws ``Failure`` when
    ///   the load fails, which ``status`` reports too, or ``Failure/invalidContext`` for a context
    ///   Split can't take, which changes nothing.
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

    /// Loads the definitions again each time they are the configuration's `refreshInterval` old,
    /// until the task running it is cancelled.
    ///
    /// The wait counts from the end of the latest load, a start's included. Before the first load
    /// has ended, and while a load runs, it waits for the loads to end instead, so nothing
    /// refreshes before the first start, and a start still loading when the definitions come of
    /// age refreshes them itself. A refresh makes a new SDK client for the latest start's context,
    /// which asks Split only for the changes since the definitions in the SDK's cache. Its failure
    /// is reported through ``status`` and doesn't end the refreshes.
    ///
    /// The task running this holds the vendor, so the vendor isn't released, and its SDK client
    /// isn't destroyed, until that task is cancelled. Cancel it when you are done with the vendor.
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
