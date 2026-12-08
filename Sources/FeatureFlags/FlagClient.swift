import Afluent
import AsyncAlgorithms

/// The one API app code asks for a flag's value, whichever vendors answer behind it.
///
/// A tripped ``CircuitBreaker`` guarding the flag comes first, giving the flag its off value. Then
/// an override in the client's ``OverrideStore``, then the value the flag was locked at in its
/// ``LockStore``, then the vendors' answers in priority order: the first vendor whose answer the
/// flag's type holds wins, and a vendor that has no answer, fails, or answers with another type
/// passes the flag to the next. A flag with none of them has its default value, so evaluating
/// never fails.
///
/// ```swift
/// let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
/// client.value(of: FeatureFlag("new-checkout", default: false))  // true
///
/// let remote = StaticVendor(["new-checkout": .bool(false)], name: "remote")
/// let bundled = StaticVendor(["new-checkout": .bool(true), "dark-mode": .bool(true)], name: "bundled")
/// let fallback = FlagClient(vendors: [remote, bundled])
/// fallback.evaluation(of: FeatureFlag("dark-mode", default: false))  // true, resolved by "bundled"
/// ```
///
/// ``lock(_:in:)`` keeps a flag at the value it has for a subject when a feature starts, whatever
/// the vendors answer later, until ``unlock(_:in:)`` ends the lock. Each subject, by its context's
/// targeting key, has locks of its own, so one client serves many. ``trip(_:by:)`` shuts off every
/// flag a breaker guards, until ``reset(_:by:)``; a breaker's vendor flag
/// (``CircuitBreaker/vendorKey``) and a failing health check
/// (``monitor(_:every:clock:healthCheck:)``) trip it too.
/// ``values(of:in:)`` streams a flag's value as the vendors' values, the overrides, the locks and
/// its breakers change, and ``states(of:in:)`` streams a breaker's state. Given an
/// ``ExposureReporter``, the client reports each value app code reads as an ``Exposure``.
public struct FlagClient: Sendable {
    /// The vendors that resolve flags, in priority order: the first whose answer a flag's type
    /// holds wins.
    public let vendors: [any Vendor]
    /// The overrides that take the place of the vendors' answers.
    public let overrides: any OverrideStore
    /// The values flags were locked at for each subject, which take the place of the vendors'
    /// answers below the overrides.
    public let locks: any LockStore
    /// The state of each circuit breaker, which shuts off the flags it guards above everything
    /// else.
    public let breakers: any CircuitBreakerStore
    /// Where each value app code reads is reported as an ``Exposure``, or `nil` to report none.
    public let reporter: (any ExposureReporter)?

    /// A client of `vendors` in priority order, with `locks` above them, `overrides` above those
    /// and `breakers` above all of them.
    ///
    /// - Parameters:
    ///   - vendors: The vendors that resolve flags, highest priority first. With none, every flag
    ///     below its breakers, override and lock has its default value.
    ///   - overrides: The overrides that take the place of the vendors' answers and the locks; an
    ///     empty ``InMemoryOverrideStore`` unless given.
    ///   - locks: The values flags were locked at, which take the place of the vendors' answers;
    ///     an empty ``InMemoryLockStore`` unless given.
    ///   - breakers: The state of each circuit breaker, which shuts off the flags it guards; an
    ///     ``InMemoryCircuitBreakerStore`` with every breaker reset unless given.
    ///   - reporter: Where each value app code reads is reported as an ``Exposure``; none unless
    ///     given.
    public init(
        vendors: [any Vendor],
        overrides: any OverrideStore = InMemoryOverrideStore(),
        locks: any LockStore = InMemoryLockStore(),
        breakers: any CircuitBreakerStore = InMemoryCircuitBreakerStore(),
        reporter: (any ExposureReporter)? = nil
    ) {
        self.vendors = vendors
        self.overrides = overrides
        self.locks = locks
        self.breakers = breakers
        self.reporter = reporter
    }

    /// A client of `vendor` alone, with `locks` above it, `overrides` above those and `breakers`
    /// above all of them.
    ///
    /// - Parameters:
    ///   - vendor: The vendor that resolves flags.
    ///   - overrides: The overrides that take the place of the vendor's answers and the locks; an
    ///     empty ``InMemoryOverrideStore`` unless given.
    ///   - locks: The values flags were locked at, which take the place of the vendor's answers;
    ///     an empty ``InMemoryLockStore`` unless given.
    ///   - breakers: The state of each circuit breaker, which shuts off the flags it guards; an
    ///     ``InMemoryCircuitBreakerStore`` with every breaker reset unless given.
    ///   - reporter: Where each value app code reads is reported as an ``Exposure``; none unless
    ///     given.
    public init(
        vendor: any Vendor,
        overrides: any OverrideStore = InMemoryOverrideStore(),
        locks: any LockStore = InMemoryLockStore(),
        breakers: any CircuitBreakerStore = InMemoryCircuitBreakerStore(),
        reporter: (any ExposureReporter)? = nil
    ) {
        self.init(vendors: [vendor], overrides: overrides, locks: locks, breakers: breakers, reporter: reporter)
    }

    /// The value of `flag` for `context`, and why it has it.
    ///
    /// An override or a locked value that `flag`'s type can't hold, such as one an app's own store
    /// kept from before the flag's type changed, is ignored, and the next source is asked.
    ///
    /// It reports no ``Exposure``: it is how tools such as a debug drawer inspect a flag without
    /// exposing anyone to it. App code that acts on the value reads it with ``value(of:in:)``.
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: The off value of the first breaker guarding `flag` that is tripped, else
    ///   `flag`'s override, else the value it was locked at, else the answer of the first vendor
    ///   whose answer `flag`'s type holds, with that vendor's ``Vendor/name``, else `flag`'s
    ///   default value: for reason ``FlagEvaluation/Reason/error(_:)`` with the first failure in
    ///   vendor order when a vendor threw or answered with another type, else
    ///   ``FlagEvaluation/Reason/default``. So between a vendor that isn't ready and one that
    ///   failed, the earlier one's code wins (``FlagEvaluation/ErrorCode/vendorNotReady`` or
    ///   ``FlagEvaluation/ErrorCode/vendorFailure``).
    /// - Complexity: One state read per breaker guarding `flag`, with at most one resolve per
    ///   vendor for each of their vendor keys, then at most one resolve per vendor, stopping at
    ///   the first usable answer.
    public func evaluation<Value>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> FlagEvaluation<Value> {
        if let offValue = offValue(of: flag, in: context) {
            return FlagEvaluation(value: offValue, reason: .circuitBreaker)
        }
        if let override = overrides.value(forKey: flag.key), let value = try? Value(flagValue: override) {
            return FlagEvaluation(value: value, reason: .override)
        }
        if let locked = locks.value(for: LockKey(flagKey: flag.key, targetingKey: context.targetingKey)),
           let value = flag.value(lockedAt: locked) {
            return FlagEvaluation(value: value, reason: .locked)
        }
        var firstFailure: FlagEvaluation<Value>.ErrorCode?
        for vendor in vendors {
            switch vendor.answer(for: flag, in: context) {
            case .usable(let value):
                return FlagEvaluation(value: value, reason: .resolved(by: vendor.name))
            case .missing:
                continue
            case .failed(let failure):
                firstFailure = firstFailure ?? failure
            }
        }
        return FlagEvaluation(value: flag.defaultValue, reason: firstFailure.map { .error($0) } ?? .default)
    }

    /// The value of `flag` for `context`: the off value of a tripped breaker guarding it, its
    /// override, the value it was locked at, the first usable vendor answer, or `flag`'s default
    /// value.
    ///
    /// Each call reports one ``Exposure`` of kind ``Exposure/Kind/flag`` to ``reporter``.
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: The off value of the first breaker guarding `flag` that is tripped, else
    ///   `flag`'s override, else the value it was locked at, else the answer of the first vendor
    ///   whose answer `flag`'s type holds, else `flag`'s default value.
    public func value<Value>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> Value {
        reported(evaluation(of: flag, in: context), of: flag.key, as: .flag, in: context).value
    }

    /// The value of `flag` for `context`, then its value again each time it changes.
    ///
    /// Each value is resolved as ``value(of:in:)`` resolves it, after every change any vendor or the
    /// override store reports for `flag`'s key or the vendor key of a breaker guarding it, every
    /// change the lock store reports for `flag`'s lock for `context`'s subject, and every change
    /// the circuit breaker store reports for a breaker guarding `flag`. So a key every vendor stops
    /// answering for, or fails to resolve, gives `flag`'s default value, a locked flag keeps its
    /// value until it is unlocked, and a tripped breaker gives its off value until every source
    /// that tripped it resets it. A value equal
    /// to the one before it isn't repeated, so a change in a vendor that a higher-priority vendor's
    /// answer shadows emits nothing. Nothing is resolved until the first element is requested, and
    /// each iteration resolves on its own. Each element emitted reports one ``Exposure`` of kind
    /// ``Exposure/Kind/flag`` to ``reporter``.
    ///
    /// ```swift
    /// for try await isOn in client.values(of: FeatureFlag("new-checkout", default: false)) {
    ///     checkoutButton.isHidden = !isOn
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: A sequence of the flag's values, which ends when every vendor's
    ///   ``Vendor/changes``, the overrides' ``OverrideStore/changes``, the locks'
    ///   ``LockStore/changes`` and the breakers' ``CircuitBreakerStore/changes`` have all ended.
    ///   An ``InMemoryOverrideStore``'s, an ``InMemoryLockStore``'s and an
    ///   ``InMemoryCircuitBreakerStore``'s never end.
    /// - Throws: Whatever any vendor's ``Vendor/changes``, ``OverrideStore/changes``,
    ///   ``LockStore/changes`` or ``CircuitBreakerStore/changes`` throws, which cancels the reading
    ///   of the others; `CancellationError` once the iterating task is cancelled, which cancels
    ///   the reading of every source.
    /// - Complexity: One evaluation per change reported for `flag`'s key, one of its breakers or
    ///   one of their vendor keys.
    public func values<Value: Equatable>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> some AsyncSequence<Value, any Error> & Sendable {
        values(of: flag, as: .flag, in: context)
    }

    // The evaluations behind values(of:in:), repeats included, which report nothing: that drops
    // the repeated values, then reports each one it emits.
    func evaluations<Value: Equatable>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext
    ) -> some AsyncSequence<FlagEvaluation<Value>, any Error> & Sendable {
        // Afluent has no operator to put one sequence after another, so `chain` comes from
        // swift-async-algorithms. Its `merge` traps on WASI and takes at most three sequences, so
        // the sources are interleaved by Afluent's `flatMap(maxSubscriptions: .unlimited)`, which
        // reads each in a child task and cancels them all when the stream ends or one throws.
        // From the request for the second element on, it reads each source as fast as it
        // produces, into an unbounded buffer: a consumer that stops pulling buffers a vendor's
        // keys without bound, chosen over a bounded buffer because dropping a key change would
        // miss a re-resolve.
        // The result is Sendable, so callers can pass it to other operators in turn: `Deferred`
        // holds only a `@Sendable` closure. `Deferred` needs a Sendable upstream, which the
        // `AsyncIteratorSequence` over each `changes` iterator is, because an `AnyAsyncSequence`'s
        // iterator is Sendable.
        Deferred {
            // Listen to every source before resolving the current value, so a change made in
            // between is heard. Each source is erased, so the merge takes any number of vendors.
            let vendorChanges = vendors.map { AsyncIteratorSequence($0.changes.makeAsyncIterator()).eraseToAnyAsyncSequence() }
            let overrideChanges = AsyncIteratorSequence(overrides.changes.makeAsyncIterator()).eraseToAnyAsyncSequence()
            // A lock is a subject's own, so another subject's lock of the same flag wakes nothing.
            let targetingKey = context.targetingKey
            let lockChanges = AsyncIteratorSequence(locks.changes.makeAsyncIterator())
                .filter { $0.targetingKey == targetingKey }
                .map(\.flagKey)
                .eraseToAnyAsyncSequence()
            let breakerChanges = AsyncIteratorSequence(breakers.changes.makeAsyncIterator())
            // A guarding breaker's vendor flag is resolved through the vendors, so its key's
            // changes wake the stream as the flag's own do.
            let keys = Set([flag.key] + flag.guards.compactMap(\.breaker.vendorKey))
            let breakerNames = Set(flag.guards.map(\.breaker.name))
            let keyChanges = (vendorChanges + [overrideChanges, lockChanges]).async
                .flatMap(maxSubscriptions: .unlimited) { $0 }
                .filter { keys.contains($0) }
            return chain(
                Just(evaluation(of: flag, in: context)),
                [
                    keyChanges.eraseToAnyAsyncSequence(),
                    breakerChanges.filter { breakerNames.contains($0) }.eraseToAnyAsyncSequence()
                ]
                .async
                .flatMap(maxSubscriptions: .unlimited) { $0 }
                .map { _ in evaluation(of: flag, in: context) }
            )
        }
    }

    /// Overrides `flag` with `value`, after checking that `flag`'s type can hold it, and reports
    /// the change to the listeners of `flag`'s ``values(of:in:)``.
    ///
    /// ```swift
    /// try client.setOverride(.bool(true), for: FeatureFlag("new-checkout", default: false))
    /// ```
    ///
    /// - Parameters:
    ///   - value: The override.
    ///   - flag: The flag to override.
    /// - Throws: ``TypeMismatch`` when `flag`'s type can't hold `value`; nothing is stored then.
    public func setOverride<Value>(_ value: FlagValue, for flag: FeatureFlag<Value>) throws(TypeMismatch) {
        _ = try Value(flagValue: value)
        overrides.updateValue(value, forKey: flag.key)
    }

    /// Removes `flag`'s override, so the vendors answer for it again.
    ///
    /// - Parameter flag: The flag whose override to remove.
    public func removeOverride<Value>(for flag: FeatureFlag<Value>) {
        overrides.removeValue(forKey: flag.key)
    }

    /// Removes every override, so the vendors answer for every flag again.
    public func removeAllOverrides() {
        overrides.removeAll()
    }

    /// Locks `flag` for `context`'s subject at the value it has below its override, the first
    /// vendor answer its type holds or its default, so it keeps that value for that subject
    /// whatever the vendors answer later, until ``unlock(_:in:)``; and reports the change to the
    /// listeners of `flag`'s ``values(of:in:)`` for that subject.
    ///
    /// Call it when a feature starts, so the feature keeps the value it started with. The lock is
    /// kept under `flag`'s key and `context`'s targeting key, so another subject's evaluation never
    /// sees it, and every context without a targeting key shares the anonymous subject's locks. A
    /// flag already locked for the subject keeps the value it was locked at. An override still
    /// takes the place of the locked value while it is set, and is never what a flag is locked
    /// at; so does a tripped breaker's off value, and resetting the breaker gives the flag its
    /// locked value.
    ///
    /// ```swift
    /// let isOn = client.lock(FeatureFlag("new-checkout", default: false))
    /// ```
    ///
    /// - Parameters:
    ///   - flag: The flag to lock.
    ///   - context: Who and what the flag is evaluated for when it is locked, whose targeting key
    ///     the lock is kept under.
    /// - Returns: `flag`'s value from now on, as ``value(of:in:)`` gives it: a tripped breaker's
    ///   off value, else its override, else the value it is locked at. Like ``value(of:in:)``, it
    ///   reports one ``Exposure`` of kind ``Exposure/Kind/flag`` to ``reporter``.
    @discardableResult
    public func lock<Value>(
        _ flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> Value {
        // A lock the flag's type can't hold is replaced, as evaluating skips it. Reading then
        // storing isn't atomic, so two locks of one flag at the same moment may both store, the
        // later winning; both hold the value the flag had at that moment.
        let key = LockKey(flagKey: flag.key, targetingKey: context.targetingKey)
        if locks.value(for: key).flatMap(flag.value(lockedAt:)) == nil {
            locks.updateValue(lockedValue(of: flag, in: context), for: key)
        }
        return value(of: flag, in: context)
    }

    /// Ends `flag`'s lock for `context`'s subject, so the vendors answer for it again, and reports
    /// the change to the listeners of `flag`'s ``values(of:in:)`` for that subject.
    ///
    /// Other subjects' locks of `flag` stay.
    ///
    /// - Parameters:
    ///   - flag: The flag to unlock.
    ///   - context: The context whose subject's lock to end.
    public func unlock<Value>(_ flag: FeatureFlag<Value>, in context: EvaluationContext = EvaluationContext()) {
        locks.removeValue(for: LockKey(flagKey: flag.key, targetingKey: context.targetingKey))
    }

    /// Ends every lock of `context`'s subject, and reports each to the listeners of its flag's
    /// ``values(of:in:)`` for that subject.
    ///
    /// A server calls it when a subject's session ends, so its lock store doesn't keep the locks
    /// of every subject it has served. Other subjects' locks stay.
    ///
    /// ```swift
    /// client.unlockAll(in: EvaluationContext(targetingKey: "user-42"))
    /// ```
    ///
    /// - Parameter context: The context whose subject's locks to end.
    public func unlockAll(in context: EvaluationContext) {
        locks.removeAll(forTargetingKey: context.targetingKey)
    }

    // What `flag` is locked at: the first vendor answer `flag`'s type holds, else its default.
    // Lazy, so the vendors after that answer aren't asked.
    private func lockedValue<Value>(of flag: FeatureFlag<Value>, in context: EvaluationContext) -> LockedValue {
        let answers = vendors.lazy.compactMap { try? $0.resolve(flag.key, in: context) }
        guard let answer = answers.first(where: { (try? Value(flagValue: $0)) != nil }) else {
            return .default
        }
        return .value(answer)
    }
}

extension FeatureFlag {
    /// The flag's value when it is locked at `locked`, or `nil` when its type can't hold it.
    fileprivate func value(lockedAt locked: LockedValue) -> Value? {
        switch locked {
        case .value(let answer): try? Value(flagValue: answer)
        case .default: defaultValue
        }
    }
}
