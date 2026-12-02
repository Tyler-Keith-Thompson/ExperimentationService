#if canImport(Statsig)
import Afluent
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
import Statsig
import Synchronization

// A class, as the other example vendors are: every holder of the vendor sees one SDK client. It
// keeps no copy of the values; `resolve` reads the SDK's, and `changes` is the service's, fed by
// the SDK's user-update listener.
//
// It refreshes on `Container.statsigClock` rather than with the SDK's `enableAutoValueUpdate`,
// whose Foundation Timer runs on a run loop no test can advance. Each refresh waits until the
// latest load is `refreshInterval` old, so a start resets the wait, and a test that has seen a
// load finish can advance the clock past the deadline whether or not `run()` is sleeping yet.
// While a load runs, or before the first has ended, `run()` waits for the loads to settle rather
// than for a deadline, so a start that is still loading when the deadline passes refreshes the
// values itself, and a clock that doesn't wait can't spin the loop.

/// A vendor that answers from Statsig's feature gates, dynamic configs and experiments, through
/// Statsig's Swift SDK.
///
/// Statsig's client SDKs evaluate everything for one user at a time, so the vendor answers from the
/// SDK's values and ignores the context `resolve` is given; ``start(for:)`` sets the user and loads
/// their values, and ``run()`` keeps them fresh.
///
/// ```swift
/// let vendor = StatsigVendor(configuration: try StatsigConfiguration(sdkKey: settings.statsigClientKey))
/// let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
/// try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
/// let refreshing = Task { await vendor.run() }
/// ```
///
/// A key names a gate, which answers with whether it passes; a dynamic config or experiment,
/// which answers with its parameters as a structure; or a dynamic config or experiment and one of
/// its parameters, joined by a dot (`checkout_layout.button_color`), which answers with that
/// parameter. A key the SDK has no value for answers `nil`, so the client asks its next vendor.
///
/// Until a start's load succeeds, and after a failed one while the SDK holds no values for the
/// user, resolving throws `VendorError`, so a `FlagClient` gives the flag its default value with an
/// error reason; ``status`` says why.
///
/// The vendor makes an SDK client of its own (`StatsigClient`) and shuts it down when released; it
/// never touches the SDK's static `Statsig`. Make one vendor per SDK key.
public final class StatsigVendor: Vendor {
    @ConstructorInjected(Container.statsigClock) private var clock: AnyClock<Duration>
    @ConstructorInjected(Container.statsigService) private var service: any StatsigService
    private let configuration: StatsigConfiguration
    private let schedule = Mutex(RefreshSchedule())

    /// The name evaluations give as the source of the vendor's answers.
    public let name: String

    /// Where the vendor's values stand after its latest load.
    public var status: Status {
        service.status
    }

    /// The key of each value a load changes, among the keys resolved so far, sorted within one
    /// load, from when an iterator is made. A start, and a load that starts or stops the vendor
    /// answering, gives every key resolved so far as well. It ends when the vendor is released.
    public var changes: AnyAsyncSequence<String> {
        service.changes
    }

    /// A vendor for the Statsig project `configuration` names, reading the SDK through the
    /// service `Container.statsigService` gives.
    ///
    /// Resolving throws `VendorError` until a load succeeds: run ``start(for:)``.
    ///
    /// - Parameters:
    ///   - configuration: The Statsig project, and how often to refresh.
    ///   - name: The name evaluations give as the source of the vendor's answers.
    public init(configuration: StatsigConfiguration, name: String = "StatsigVendor") {
        self.configuration = configuration
        self.name = name
    }

    /// The value Statsig holds for `key`, for the user of the last ``start(for:)``: a gate's pass
    /// as a Boolean, a dynamic config's or experiment's parameters as a structure, or, for
    /// `name.parameter`, that parameter of the dynamic config or experiment `name`; `nil` when the
    /// SDK holds none.
    ///
    /// The SDK logs an exposure for the gate, config or experiment that answers, which Statsig's
    /// experiments count. The vendor evaluates for the user of its last start, so `context` is
    /// ignored.
    ///
    /// - Throws: `VendorError.notReady` when ``status`` is ``Status/notLoaded``, and
    ///   `VendorError.failed` when it is ``Status/failed(_:)``.
    /// - Complexity: O(*n*) in the size of the config the value comes from, which the SDK copies.
    public func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue? {
        try service.resolve(key)
    }

    /// A unit of work that sets the user the SDK evaluates for, then loads their values.
    ///
    /// The context's targeting key is Statsig's user ID; with none, the user is anonymous, known
    /// by the SDK's stable ID alone. The attributes `email`, `ip`, `country`, `locale`,
    /// `appVersion` and `userAgent`, as text, fill the user's fields of those names, and
    /// `customIDs`, a structure of text, its custom IDs. Every other attribute is a custom field: a
    /// Boolean or text as it is, a number as a `Double`, a list of text as a list, and any other
    /// list or structure as its JSON text; a null is left out. Run it again to switch context.
    /// Nothing changes until the work runs.
    ///
    /// - Parameter context: Who and what values are evaluated for.
    /// - Returns: The work. It ends when the values have loaded, and throws ``Failure`` when the
    ///   load fails, which ``status`` reports too, or ``Failure/invalidContext`` for a blank
    ///   targeting key, which changes nothing.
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
            let user = try StatsigUser(validating: context)
            try await service.updateUser(user, configuration: configuration, events: events).execute()
        }
    }

    /// Refreshes the current user's values each time they are the configuration's
    /// `refreshInterval` old, until the task running it is cancelled.
    ///
    /// The wait counts from the end of the latest load, a start's included. Before the first load
    /// has ended, and while a load runs, it waits for the loads to end instead, so nothing
    /// refreshes before the first start, and a start still loading when the values come of age
    /// refreshes them itself. A refresh's failure is reported through ``status`` and doesn't end
    /// the refreshes.
    ///
    /// The task running this holds the vendor, so the vendor isn't released, and its SDK client
    /// isn't shut down, until that task is cancelled. Cancel it when you are done with the vendor.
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

extension StatsigUser {
    /// The user `context` describes, as ``init(_:)`` maps it.
    ///
    /// - Throws: ``StatsigVendor/Failure/invalidContext`` for a targeting key that is empty or only
    ///   whitespace.
    fileprivate init(validating context: EvaluationContext) throws {
        if let targetingKey = context.targetingKey,
           targetingKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw StatsigVendor.Failure.invalidContext
        }
        self.init(context)
    }
}
#endif
