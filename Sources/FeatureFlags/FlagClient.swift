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
/// ``lock(_:in:)`` keeps a flag at the value it has when a feature starts, whatever the vendors
/// answer later, until ``unlock(_:)`` ends the lock. ``trip(_:)`` shuts off every flag a breaker
/// guards, until ``reset(_:)``. ``values(of:in:)`` streams a flag's value as the vendors' values,
/// the overrides, the locks and its breakers change, and ``states(of:)`` streams a breaker's
/// state.
public struct FlagClient: Sendable {
    /// The vendors that resolve flags, in priority order: the first whose answer a flag's type
    /// holds wins.
    public let vendors: [any Vendor]
    /// The overrides that take the place of the vendors' answers.
    public let overrides: any OverrideStore
    /// The values flags were locked at, which take the place of the vendors' answers below the
    /// overrides.
    public let locks: any LockStore
    /// The state of each circuit breaker, which shuts off the flags it guards above everything
    /// else.
    public let breakers: any CircuitBreakerStore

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
    public init(
        vendors: [any Vendor],
        overrides: any OverrideStore = InMemoryOverrideStore(),
        locks: any LockStore = InMemoryLockStore(),
        breakers: any CircuitBreakerStore = InMemoryCircuitBreakerStore()
    ) {
        self.vendors = vendors
        self.overrides = overrides
        self.locks = locks
        self.breakers = breakers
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
    public init(
        vendor: any Vendor,
        overrides: any OverrideStore = InMemoryOverrideStore(),
        locks: any LockStore = InMemoryLockStore(),
        breakers: any CircuitBreakerStore = InMemoryCircuitBreakerStore()
    ) {
        self.init(vendors: [vendor], overrides: overrides, locks: locks, breakers: breakers)
    }

    /// The value of `flag` for `context`, and why it has it.
    ///
    /// An override or a locked value that `flag`'s type can't hold, such as one an app's own store
    /// kept from before the flag's type changed, is ignored, and the next source is asked.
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
    /// - Complexity: One state read per breaker guarding `flag`, then at most one resolve per
    ///   vendor, stopping at the first usable answer.
    public func evaluation<Value>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> FlagEvaluation<Value> {
        if let offValue = flag.offValue(trippedIn: breakers) {
            return FlagEvaluation(value: offValue, reason: .circuitBreaker)
        }
        if let override = overrides.value(forKey: flag.key), let value = try? Value(flagValue: override) {
            return FlagEvaluation(value: value, reason: .override)
        }
        if let locked = locks.value(forKey: flag.key), let value = flag.value(lockedAt: locked) {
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
        evaluation(of: flag, in: context).value
    }

    /// The value of `flag` for `context`, then its value again each time it changes.
    ///
    /// Each value is resolved as ``value(of:in:)`` resolves it, after every change any vendor, the
    /// override store or the lock store reports for `flag`'s key, and every change the circuit
    /// breaker store reports for a breaker guarding `flag`. So a key every vendor stops answering
    /// for, or fails to resolve, gives `flag`'s default value, a locked flag keeps its value until
    /// it is unlocked, and a tripped breaker gives its off value until it is reset. A value equal
    /// to the one before it isn't repeated, so a change in a vendor that a higher-priority vendor's
    /// answer shadows emits nothing. Nothing is resolved until the first element is requested, and
    /// each iteration resolves on its own.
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
    ///   ``LockStore/changes`` or ``CircuitBreakerStore/changes`` throws. Cancelling the iterating
    ///   task ends the sequence, or throws `CancellationError` from it.
    /// - Complexity: One evaluation per change reported for `flag`'s key or one of its breakers.
    public func values<Value: Equatable>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> some AsyncSequence<Value, any Error> & Sendable {
        // Afluent has no operator to put one sequence after another, to interleave several or to
        // drop repeats, so `chain`, `merge` and `removeDuplicates` come from swift-async-algorithms.
        // The result is Sendable, so callers can pass it to those operators in turn: `Deferred`
        // holds only a `@Sendable` closure, and `removeDuplicates` keeps a Sendable base Sendable.
        // `Deferred` needs a Sendable upstream, which the `AsyncIteratorSequence` over each
        // `changes` iterator is, because an `AnyAsyncSequence`'s iterator is Sendable.
        Deferred {
            // Listen to every source before resolving the current value, so a change made in
            // between is heard. `merge` takes at most three sequences and there may be any number
            // of vendors, so each vendor's changes join the stores' in one more pairwise merge,
            // erased so the fold has one type.
            let vendorChanges = vendors.map { AsyncIteratorSequence($0.changes.makeAsyncIterator()) }
            let overrideChanges = AsyncIteratorSequence(overrides.changes.makeAsyncIterator())
            let lockChanges = AsyncIteratorSequence(locks.changes.makeAsyncIterator())
            let breakerChanges = AsyncIteratorSequence(breakers.changes.makeAsyncIterator())
            let keyChanges = vendorChanges.reduce(merge(overrideChanges, lockChanges).eraseToAnyAsyncSequence()) {
                merge($0, $1).eraseToAnyAsyncSequence()
            }
            let breakerNames = Set(flag.guards.map(\.breaker.name))
            return chain(
                Just(value(of: flag, in: context)),
                merge(
                    keyChanges.filter { $0 == flag.key },
                    breakerChanges.filter { breakerNames.contains($0) }
                )
                .map { _ in value(of: flag, in: context) }
            )
        }
        .removeDuplicates { previous, next in previous == next }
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

    /// Locks `flag` at the value it has below its override, the first vendor answer its type holds
    /// or its default, so it keeps that value whatever the vendors answer later, until
    /// ``unlock(_:)``; and reports
    /// the change to the listeners of `flag`'s ``values(of:in:)``.
    ///
    /// Call it when a feature starts, so the feature keeps the value it started with. A flag
    /// already locked keeps the value it was locked at. An override still takes the place of the
    /// locked value while it is set, and is never what a flag is locked at; so does a tripped
    /// breaker's off value, and resetting the breaker gives the flag its locked value.
    ///
    /// ```swift
    /// let isOn = client.lock(FeatureFlag("new-checkout", default: false))
    /// ```
    ///
    /// - Parameters:
    ///   - flag: The flag to lock.
    ///   - context: Who and what the flag is evaluated for when it is locked.
    /// - Returns: `flag`'s value from now on, as ``value(of:in:)`` gives it: a tripped breaker's
    ///   off value, else its override, else the value it is locked at.
    @discardableResult
    public func lock<Value>(
        _ flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> Value {
        // A lock the flag's type can't hold is replaced, as evaluating skips it. Reading then
        // storing isn't atomic, so two locks of one flag at the same moment may both store, the
        // later winning; both hold the value the flag had at that moment.
        if locks.value(forKey: flag.key).flatMap(flag.value(lockedAt:)) == nil {
            locks.updateValue(lockedValue(of: flag, in: context), forKey: flag.key)
        }
        return value(of: flag, in: context)
    }

    /// Ends `flag`'s lock, so the vendors answer for it again, and reports the change to the
    /// listeners of `flag`'s ``values(of:in:)``.
    ///
    /// - Parameter flag: The flag to unlock.
    public func unlock<Value>(_ flag: FeatureFlag<Value>) {
        locks.removeValue(forKey: flag.key)
    }

    /// Trips `breaker`, so every flag it guards has the off value it was guarded with until
    /// ``reset(_:)``, and reports the change to the listeners of ``states(of:)`` and of those
    /// flags' ``values(of:in:)``.
    ///
    /// ```swift
    /// client.trip(CircuitBreaker("payments"))
    /// ```
    ///
    /// - Parameter breaker: The breaker to trip. Tripping one already tripped changes nothing.
    public func trip(_ breaker: CircuitBreaker) {
        breakers.updateState(.tripped, of: breaker)
    }

    /// Resets `breaker`, so the flags it guards resolve as they did before it was tripped, and
    /// reports the change to the listeners of ``states(of:)`` and of those flags'
    /// ``values(of:in:)``.
    ///
    /// - Parameter breaker: The breaker to reset. Resetting one already reset changes nothing.
    public func reset(_ breaker: CircuitBreaker) {
        breakers.updateState(.reset, of: breaker)
    }

    /// The state of `breaker`.
    ///
    /// - Parameter breaker: The breaker.
    /// - Returns: ``CircuitBreaker/State/tripped`` while it shuts off the flags it guards, else
    ///   ``CircuitBreaker/State/reset``.
    public func state(of breaker: CircuitBreaker) -> CircuitBreaker.State {
        breakers.state(of: breaker)
    }

    /// The state of `breaker`, then its state again each time it changes.
    ///
    /// A state equal to the one before it isn't repeated. Nothing is read until the first element
    /// is requested, and each iteration reads on its own.
    ///
    /// ```swift
    /// for try await state in client.states(of: CircuitBreaker("payments")) {
    ///     paymentsBanner.isHidden = state == .reset
    /// }
    /// ```
    ///
    /// - Parameter breaker: The breaker to watch.
    /// - Returns: A sequence of the breaker's states, which ends when the breakers'
    ///   ``CircuitBreakerStore/changes`` end. An ``InMemoryCircuitBreakerStore``'s never end.
    /// - Throws: Whatever ``CircuitBreakerStore/changes`` throws. Cancelling the iterating task
    ///   ends the sequence, or throws `CancellationError` from it.
    /// - Complexity: One state read per change reported for `breaker`.
    public func states(of breaker: CircuitBreaker) -> some AsyncSequence<CircuitBreaker.State, any Error> & Sendable {
        Deferred {
            // Listen before reading the current state, so a change made in between is heard.
            let changes = AsyncIteratorSequence(breakers.changes.makeAsyncIterator())
            return chain(
                Just(state(of: breaker)),
                changes
                    .filter { $0 == breaker.name }
                    .map { _ in state(of: breaker) }
            )
        }
        .removeDuplicates { previousState, nextState in previousState == nextState }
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

/// What one vendor's answer is to a flag of type `Value`.
private enum VendorAnswer<Value: FlagValueConvertible> {
    /// An answer the flag's type holds.
    case usable(Value)
    /// No answer.
    case missing
    /// A failure, which passes the flag to the next vendor.
    case failed(FlagEvaluation<Value>.ErrorCode)
}

extension Vendor {
    /// The vendor's answer for `flag` in `context`, as `flag`'s type holds it.
    fileprivate func answer<Value>(for flag: FeatureFlag<Value>, in context: EvaluationContext) -> VendorAnswer<Value> {
        let answer: FlagValue?
        do {
            answer = try resolve(flag.key, in: context)
        } catch {
            switch error {
            case .notReady: return .failed(.vendorNotReady)
            case .failed: return .failed(.vendorFailure)
            }
        }
        guard let answer else {
            return .missing
        }
        do {
            return .usable(try Value(flagValue: answer))
        } catch {
            return .failed(.typeMismatch)
        }
    }
}

extension FeatureFlag {
    /// The off value of the first breaker guarding the flag that `breakers` holds tripped, or
    /// `nil` when none is.
    fileprivate func offValue(trippedIn breakers: any CircuitBreakerStore) -> Value? {
        guards.first { breakers.state(of: $0.breaker) == .tripped }?.offValue
    }

    /// The flag's value when it is locked at `locked`, or `nil` when its type can't hold it.
    fileprivate func value(lockedAt locked: LockedValue) -> Value? {
        switch locked {
        case .value(let answer): try? Value(flagValue: answer)
        case .default: defaultValue
        }
    }
}
