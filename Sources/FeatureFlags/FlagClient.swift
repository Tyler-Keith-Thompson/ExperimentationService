import Afluent
import AsyncAlgorithms

/// The one API app code asks for a flag's value, whichever vendor answers behind it.
///
/// A tripped ``CircuitBreaker`` guarding the flag comes first, giving the flag its off value. Then
/// an override in the client's ``OverrideStore``, then the value the flag was locked at in its
/// ``LockStore``, then the vendor's answer. A flag with none of them, or whose vendor fails to
/// resolve it, has its default value, so evaluating never fails.
///
/// ```swift
/// let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
/// client.value(of: FeatureFlag("new-checkout", default: false))  // true
/// ```
///
/// ``lock(_:in:)`` keeps a flag at the value it has when a feature starts, whatever the vendor
/// answers later, until ``unlock(_:)`` ends the lock. ``trip(_:)`` shuts off every flag a breaker
/// guards, until ``reset(_:)``. ``values(of:in:)`` streams a flag's value as the vendor's values,
/// the overrides, the locks and its breakers change, and ``states(of:)`` streams a breaker's
/// state.
public struct FlagClient: Sendable {
    /// The vendor that resolves flags.
    public let vendor: any Vendor
    /// The overrides that take the place of the vendor's answers.
    public let overrides: any OverrideStore
    /// The values flags were locked at, which take the place of the vendor's answers below the
    /// overrides.
    public let locks: any LockStore
    /// The state of each circuit breaker, which shuts off the flags it guards above everything
    /// else.
    public let breakers: any CircuitBreakerStore

    /// A client of `vendor`, with `locks` above it, `overrides` above those and `breakers` above
    /// all of them.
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
        self.vendor = vendor
        self.overrides = overrides
        self.locks = locks
        self.breakers = breakers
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
    ///   `flag`'s override, else the value it was locked at, else the vendor's answer, else
    ///   `flag`'s default value with the reason the vendor's answer wasn't used.
    /// - Complexity: One state read per breaker guarding `flag`, then at most one resolve.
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
        let answer: FlagValue?
        do {
            answer = try vendor.resolve(flag.key, in: context)
        } catch {
            return FlagEvaluation(value: flag.defaultValue, reason: .error(.vendorFailure))
        }
        guard let answer else {
            return FlagEvaluation(value: flag.defaultValue, reason: .default)
        }
        do {
            return FlagEvaluation(value: try Value(flagValue: answer), reason: .resolved)
        } catch {
            return FlagEvaluation(value: flag.defaultValue, reason: .error(.typeMismatch))
        }
    }

    /// The value of `flag` for `context`: the off value of a tripped breaker guarding it, its
    /// override, the value it was locked at, the vendor's answer, or `flag`'s default value.
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: The off value of the first breaker guarding `flag` that is tripped, else
    ///   `flag`'s override, else the value it was locked at, else the vendor's answer, else
    ///   `flag`'s default value.
    public func value<Value>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> Value {
        evaluation(of: flag, in: context).value
    }

    /// The value of `flag` for `context`, then its value again each time it changes.
    ///
    /// Each value is resolved as ``value(of:in:)`` resolves it, after every change the vendor, the
    /// override store or the lock store reports for `flag`'s key, and every change the circuit
    /// breaker store reports for a breaker guarding `flag`. So a key the vendor stops answering
    /// for, or fails to resolve, gives `flag`'s default value, a locked flag keeps its value until
    /// it is unlocked, and a tripped breaker gives its off value until it is reset. A value equal
    /// to the one before it isn't repeated. Nothing is resolved until the first element is
    /// requested, and each iteration resolves on its own.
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
    /// - Returns: A sequence of the flag's values, which ends when the vendor's
    ///   ``Vendor/changes``, the overrides' ``OverrideStore/changes``, the locks'
    ///   ``LockStore/changes`` and the breakers' ``CircuitBreakerStore/changes`` have all ended.
    ///   An ``InMemoryOverrideStore``'s, an ``InMemoryLockStore``'s and an
    ///   ``InMemoryCircuitBreakerStore``'s never end.
    /// - Throws: Whatever ``Vendor/changes``, ``OverrideStore/changes``, ``LockStore/changes`` or
    ///   ``CircuitBreakerStore/changes`` throws. Cancelling the iterating task ends the sequence,
    ///   or throws `CancellationError` from it.
    /// - Complexity: One evaluation per change reported for `flag`'s key or one of its breakers.
    public func values<Value: Equatable>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> some AsyncSequence<Value, any Error> {
        // Afluent has no operator to put one sequence after another, to interleave several or to
        // drop repeats, so `chain`, `merge` and `removeDuplicates` come from swift-async-algorithms.
        Deferred {
            // Listen to all four before resolving the current value, so a change made in between
            // is heard. `merge` takes at most three sequences, so the breakers' join the others'.
            let vendorChanges = AsyncIteratorSequence(vendor.changes.makeAsyncIterator())
            let overrideChanges = AsyncIteratorSequence(overrides.changes.makeAsyncIterator())
            let lockChanges = AsyncIteratorSequence(locks.changes.makeAsyncIterator())
            let breakerChanges = AsyncIteratorSequence(breakers.changes.makeAsyncIterator())
            let breakerNames = Set(flag.guards.map(\.breaker.name))
            return chain(
                Just(value(of: flag, in: context)),
                merge(
                    merge(vendorChanges, overrideChanges, lockChanges).filter { $0 == flag.key },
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

    /// Removes `flag`'s override, so the vendor answers for it again.
    ///
    /// - Parameter flag: The flag whose override to remove.
    public func removeOverride<Value>(for flag: FeatureFlag<Value>) {
        overrides.removeValue(forKey: flag.key)
    }

    /// Removes every override, so the vendor answers for every flag again.
    public func removeAllOverrides() {
        overrides.removeAll()
    }

    /// Locks `flag` at the value it has below its override, the vendor's answer or its default,
    /// so it keeps that value whatever the vendor answers later, until ``unlock(_:)``; and reports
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

    /// Ends `flag`'s lock, so the vendor answers for it again, and reports the change to the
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
    public func states(of breaker: CircuitBreaker) -> some AsyncSequence<CircuitBreaker.State, any Error> {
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

    // What `flag` is locked at: the vendor's answer when `flag`'s type holds it, else its default.
    private func lockedValue<Value>(of flag: FeatureFlag<Value>, in context: EvaluationContext) -> LockedValue {
        guard let answer = try? vendor.resolve(flag.key, in: context), (try? Value(flagValue: answer)) != nil else {
            return .default
        }
        return .value(answer)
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
