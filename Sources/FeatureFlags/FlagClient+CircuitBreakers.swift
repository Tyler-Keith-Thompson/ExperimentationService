import Afluent
import AsyncAlgorithms

extension FlagClient {
    /// Trips `breaker` by `source`, so every flag it guards has the off value it was guarded with
    /// until every source that tripped it resets it, and reports the change to the listeners of
    /// ``states(of:in:)`` and of those flags' ``values(of:in:)``.
    ///
    /// ```swift
    /// client.trip(CircuitBreaker("payments"))
    /// ```
    ///
    /// - Parameters:
    ///   - breaker: The breaker to trip. Tripping one `source` already tripped changes nothing.
    ///   - source: What trips it: app code unless given.
    public func trip(_ breaker: CircuitBreaker, by source: CircuitBreaker.Source = .code) {
        breakers.trip(breaker, by: source)
    }

    /// Ends `source`'s trip of `breaker`, and reports the change to the listeners of
    /// ``states(of:in:)`` and of the flags it guards' ``values(of:in:)``.
    ///
    /// A trip by another source stays in place, so the flags `breaker` guards resolve as before
    /// only once no source has it tripped.
    ///
    /// - Parameters:
    ///   - breaker: The breaker to reset. Resetting a source that hasn't tripped it changes
    ///     nothing.
    ///   - source: The source whose trip ends: app code unless given.
    public func reset(_ breaker: CircuitBreaker, by source: CircuitBreaker.Source = .code) {
        breakers.reset(breaker, by: source)
    }

    /// The state of `breaker` for `context`: the sources the client's ``breakers`` hold tripping
    /// it, with ``CircuitBreaker/Source/vendor`` added while the client's vendors answer `true`
    /// for its ``CircuitBreaker/vendorKey``.
    ///
    /// - Parameters:
    ///   - breaker: The breaker.
    ///   - context: Who and what the breaker's vendor flag is resolved for.
    /// - Returns: ``CircuitBreaker/State/tripped(_:)`` with every source that has it tripped, else
    ///   ``CircuitBreaker/State/reset``.
    /// - Complexity: One read of the store, then, for a breaker with a vendor key, at most one
    ///   resolve per vendor, stopping at the first Boolean answer.
    public func state(
        of breaker: CircuitBreaker,
        in context: EvaluationContext = EvaluationContext()
    ) -> CircuitBreaker.State {
        let stored = breakers.state(of: breaker).sources
        return CircuitBreaker.State(
            sources: breaker.isTripped(byFirstAnswerOf: vendors, in: context) ? stored.union([.vendor]) : stored
        )
    }

    /// The state of `breaker` for `context`, then its state again each time it changes.
    ///
    /// The state is read again after every change the breakers report for `breaker`, and every
    /// change a vendor reports for its ``CircuitBreaker/vendorKey``. A state equal to the one before
    /// it isn't repeated. Nothing is read until the first element is requested, and each iteration
    /// reads on its own.
    ///
    /// ```swift
    /// for try await state in client.states(of: CircuitBreaker("payments")) {
    ///     paymentsBanner.isHidden = state == .reset
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - breaker: The breaker to watch.
    ///   - context: Who and what the breaker's vendor flag is resolved for.
    /// - Returns: A sequence of the breaker's states, which ends when the breakers'
    ///   ``CircuitBreakerStore/changes`` end and, for a breaker with a vendor key, every vendor's
    ///   ``Vendor/changes`` too. An ``InMemoryCircuitBreakerStore``'s never end.
    /// - Throws: Whatever ``CircuitBreakerStore/changes`` or, for a breaker with a vendor key, a
    ///   vendor's ``Vendor/changes`` throws, which cancels the reading of the others;
    ///   `CancellationError` once the iterating task is cancelled, which cancels the reading of
    ///   every source.
    /// - Complexity: One state read per change reported for `breaker` or its vendor key.
    public func states(
        of breaker: CircuitBreaker,
        in context: EvaluationContext = EvaluationContext()
    ) -> some AsyncSequence<CircuitBreaker.State, any Error> & Sendable {
        Deferred {
            // Listen before reading the current state, so a change made in between is heard. A
            // breaker without a vendor key listens to no vendor, so its stream ends with the
            // breakers' changes alone.
            let nameChanges = AsyncIteratorSequence(breakers.changes.makeAsyncIterator())
                .filter { $0 == breaker.name }
            let vendorKeyChanges = (breaker.vendorKey == nil ? [] : vendors).map { vendor in
                AsyncIteratorSequence(vendor.changes.makeAsyncIterator())
                    .filter { $0 == breaker.vendorKey }
                    .eraseToAnyAsyncSequence()
            }
            // Interleaved as values(of:in:) interleaves its sources (FlagClient.swift says why).
            let changes = ([nameChanges.eraseToAnyAsyncSequence()] + vendorKeyChanges).async
                .flatMap(maxSubscriptions: .unlimited) { $0 }
            return chain(
                Just(state(of: breaker, in: context)),
                changes.map { _ in state(of: breaker, in: context) }
            )
        }
        .removeDuplicates { previousState, nextState in previousState == nextState }
    }

    /// Runs `healthCheck` now and then again `interval` after each check ends, on `clock`, tripping
    /// `breaker` by ``CircuitBreaker/Source/healthCheck`` while it fails, until the calling task is
    /// cancelled.
    ///
    /// A check that throws trips the breaker, and the next one that returns resets that trip,
    /// leaving any other source's in place. The checks run one at a time, and each waits `interval`
    /// from the end of the one before, so a check that takes longer than `interval` delays the
    /// next rather than bringing several on at once. A check that ends after the task is
    /// cancelled, however it ends, trips nothing.
    ///
    /// The trip belongs to the breaker, not to the monitoring. Cancelling the task leaves a trip
    /// from the last failed check in place, so the breaker stays shut until a passing check or
    /// ``reset(_:by:)`` with ``CircuitBreaker/Source/healthCheck`` ends it. Every monitor of one
    /// breaker trips and resets that same source, so with two of them, a check of either that
    /// passes ends the trip a failing check of the other made.
    ///
    /// ```swift
    /// let monitoring = Task {
    ///     try await client.monitor(payments, every: .seconds(30), clock: ContinuousClock()) {
    ///         try await paymentsService.ping()
    ///     }
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - breaker: The breaker the check trips.
    ///   - interval: How long from the end of one check to the start of the next.
    ///   - clock: The clock the waits between checks are measured on.
    ///   - healthCheck: The check: it returns when the breaker's feature is healthy, and throws
    ///     when it isn't.
    /// - Throws: ``NonPositiveHealthCheckInterval`` when `interval` is zero or less, before any
    ///   check runs. Cancellation ends the monitoring without an error.
    public func monitor(
        _ breaker: CircuitBreaker,
        every interval: Duration,
        clock: some Clock<Duration>,
        healthCheck: @Sendable () async throws -> Void
    ) async throws(NonPositiveHealthCheckInterval) {
        guard interval > .zero else {
            throw NonPositiveHealthCheckInterval()
        }
        await check(breaker, with: healthCheck)
        // A sleep after each check rather than Afluent's TimerSequence, whose ticks keep a fixed
        // schedule: a check that overran it would be followed by one check per tick it missed.
        while true {
            do {
                try await clock.sleep(for: interval)
            } catch {
                // A clock's sleep throws when the task is cancelled, which ends the monitoring.
                return
            }
            await check(breaker, with: healthCheck)
        }
    }

    /// The off value of the first breaker guarding `flag` that is tripped for `context`, or `nil`
    /// when none is.
    func offValue<Value>(of flag: FeatureFlag<Value>, in context: EvaluationContext) -> Value? {
        flag.guards.first { state(of: $0.breaker, in: context) != .reset }?.offValue
    }

    // Runs one health check, and trips or resets `breaker` by its result.
    private func check(_ breaker: CircuitBreaker, with healthCheck: @Sendable () async throws -> Void) async {
        do {
            try await healthCheck()
            breakers.reset(breaker, by: .healthCheck)
        } catch {
            // A check the cancellation cut short says nothing about the feature's health.
            guard !Task.isCancelled else {
                return
            }
            breakers.trip(breaker, by: .healthCheck)
        }
    }
}

extension CircuitBreaker {
    /// Whether the first Boolean answer `vendors` give for the breaker's vendor key in `context`
    /// is `true`; `false` for a breaker without a vendor key or when no vendor answers with a
    /// Boolean.
    fileprivate func isTripped(byFirstAnswerOf vendors: [any Vendor], in context: EvaluationContext) -> Bool {
        guard let vendorKey else {
            return false
        }
        // A loop rather than `lazy.compactMap(...).first`, which asks the first vendor with a
        // Boolean answer twice: once to find the start index, again to read it.
        let killSwitch = FeatureFlag(vendorKey, default: false)
        for vendor in vendors {
            if case .usable(let isOn) = vendor.answer(for: killSwitch, in: context) {
                return isOn
            }
        }
        return false
    }
}
