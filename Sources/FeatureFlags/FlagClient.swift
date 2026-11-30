import Afluent
import AsyncAlgorithms

/// The one API app code asks for a flag's value, whichever vendor answers behind it.
///
/// An override in the client's ``OverrideStore`` comes first, then the value the flag was locked
/// at in its ``LockStore``, then the vendor's answer. A flag with none of them, or whose vendor
/// fails to resolve it, has its default value, so evaluating never fails.
///
/// ```swift
/// let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
/// client.value(of: FeatureFlag("new-checkout", default: false))  // true
/// ```
///
/// ``lock(_:in:)`` keeps a flag at the value it has when a feature starts, whatever the vendor
/// answers later, until ``unlock(_:)`` ends the lock. ``values(of:in:)`` streams a flag's value as
/// the vendor's values, the overrides and the locks change.
public struct FlagClient: Sendable {
    /// The vendor that resolves flags.
    public let vendor: any Vendor
    /// The overrides that take the place of the vendor's answers.
    public let overrides: any OverrideStore
    /// The values flags were locked at, which take the place of the vendor's answers below the
    /// overrides.
    public let locks: any LockStore

    /// A client of `vendor`, with `locks` above it and `overrides` above those.
    ///
    /// - Parameters:
    ///   - vendor: The vendor that resolves flags.
    ///   - overrides: The overrides that take the place of the vendor's answers and the locks; an
    ///     empty ``InMemoryOverrideStore`` unless given.
    ///   - locks: The values flags were locked at, which take the place of the vendor's answers;
    ///     an empty ``InMemoryLockStore`` unless given.
    public init(
        vendor: any Vendor,
        overrides: any OverrideStore = InMemoryOverrideStore(),
        locks: any LockStore = InMemoryLockStore()
    ) {
        self.vendor = vendor
        self.overrides = overrides
        self.locks = locks
    }

    /// The value of `flag` for `context`, and why it has it.
    ///
    /// An override or a locked value that `flag`'s type can't hold, such as one an app's own store
    /// kept from before the flag's type changed, is ignored, and the next source is asked.
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: `flag`'s override, else the value it was locked at, else the vendor's answer,
    ///   else `flag`'s default value with the reason the vendor's answer wasn't used.
    public func evaluation<Value>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> FlagEvaluation<Value> {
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

    /// The value of `flag` for `context`: its override, the value it was locked at, the vendor's
    /// answer, or `flag`'s default value.
    ///
    /// - Parameters:
    ///   - flag: The flag to evaluate.
    ///   - context: Who and what the flag is evaluated for.
    /// - Returns: `flag`'s override, else the value it was locked at, else the vendor's answer,
    ///   else `flag`'s default value.
    public func value<Value>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> Value {
        evaluation(of: flag, in: context).value
    }

    /// The value of `flag` for `context`, then its value again each time it changes.
    ///
    /// Each value is resolved as ``value(of:in:)`` resolves it, after every change the vendor, the
    /// override store or the lock store reports for `flag`'s key, so a key the vendor stops
    /// answering for, or fails to resolve, gives `flag`'s default value, and a locked flag keeps
    /// its value until it is unlocked. A value equal to the one before it isn't repeated. Nothing
    /// is resolved until the first element is requested, and each iteration resolves on its own.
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
    ///   ``Vendor/changes``, the overrides' ``OverrideStore/changes`` and the locks'
    ///   ``LockStore/changes`` have all ended. An ``InMemoryOverrideStore``'s and an
    ///   ``InMemoryLockStore``'s never end.
    /// - Throws: Whatever ``Vendor/changes``, ``OverrideStore/changes`` or ``LockStore/changes``
    ///   throws. Cancelling the iterating task ends the sequence, or throws `CancellationError`
    ///   from it.
    /// - Complexity: One resolve per change reported for `flag`'s key.
    public func values<Value: Equatable>(
        of flag: FeatureFlag<Value>,
        in context: EvaluationContext = EvaluationContext()
    ) -> some AsyncSequence<Value, any Error> {
        // Afluent has no operator to put one sequence after another, to interleave several or to
        // drop repeats, so `chain`, `merge` and `removeDuplicates` come from swift-async-algorithms.
        Deferred {
            // Listen to all three before resolving the current value, so a change made in between
            // is heard.
            let vendorChanges = AsyncIteratorSequence(vendor.changes.makeAsyncIterator())
            let overrideChanges = AsyncIteratorSequence(overrides.changes.makeAsyncIterator())
            let lockChanges = AsyncIteratorSequence(locks.changes.makeAsyncIterator())
            return chain(
                Just(value(of: flag, in: context)),
                merge(vendorChanges, overrideChanges, lockChanges)
                    .filter { $0 == flag.key }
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
    /// locked value while it is set, and is never what a flag is locked at.
    ///
    /// ```swift
    /// let isOn = client.lock(FeatureFlag("new-checkout", default: false))
    /// ```
    ///
    /// - Parameters:
    ///   - flag: The flag to lock.
    ///   - context: Who and what the flag is evaluated for when it is locked.
    /// - Returns: `flag`'s value from now on, as ``value(of:in:)`` gives it: its override, else
    ///   the value it is locked at.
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

    // What `flag` is locked at: the vendor's answer when `flag`'s type holds it, else its default.
    private func lockedValue<Value>(of flag: FeatureFlag<Value>, in context: EvaluationContext) -> LockedValue {
        guard let answer = try? vendor.resolve(flag.key, in: context), (try? Value(flagValue: answer)) != nil else {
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
