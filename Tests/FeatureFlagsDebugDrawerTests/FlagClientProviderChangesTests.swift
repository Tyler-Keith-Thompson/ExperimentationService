// The tests run on the Mac; Linux builds this target empty, without DebugDrawer.
// Each test is self-contained: it builds its own client, vendor and provider, and waits on the
// stream or on a gate, never on time.
#if os(macOS)
import Afluent
import DebugDrawerFeatureFlagsPlugin
import FeatureFlags
import FeatureFlagsDebugDrawer
import Mockable
import Testing

@Suite("FlagClientProvider.changes", .timeLimit(.minutes(1)))
struct FlagClientProviderChangesTests {
    @Test("A vendor that loads yields a change, and the row then says the vendor resolved it, even with the default's value")
    func vendorLoads() async throws {
        let greeting = FeatureFlags.FeatureFlag("greeting", default: "Hi")
        let store = FlagValueStore()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("remote")
            .changes.willReturn(store.changes)
            .resolve(.any, in: .any).willProduce { key, _ throws(VendorError) in
                // Not ready until its first values land, as a vendor before its first fetch.
                guard !store.values.isEmpty else {
                    throw .notReady
                }
                return store[key]
            }
        let sut = try FlagClientProvider(client: FlagClient(vendor: vendor), entries: [.flag(greeting)])
        let loadedValues: [String: FlagValue] = ["greeting": .string("Hi")]
        let expectedBefore = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(
                key: "greeting",
                liveValue: .string("Hi"),
                detail: "Reason: a vendor hadn't loaded yet, so the default"
            )
        ]
        let expectedAfter = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "greeting", liveValue: .string("Hi"), detail: "Reason: resolved by remote")
        ]
        let actualBefore = sut.flags()
        var iterator = sut.changes.makeAsyncIterator()

        store.replaceValues(with: loadedValues)
        let change: Void? = await iterator.next()

        #expect(actualBefore == expectedBefore)
        #expect(change != nil)
        #expect(sut.flags() == expectedAfter)
    }

    @Test("Setting an override through the provider yields a change, and clearing it yields another")
    func overrideSetAndCleared() async throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)], name: "remote"))
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout)])
        let override = FeatureFlagValue.bool(false)
        let expectedOverridden = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "new-checkout", liveValue: .bool(true), detail: "Reason: overridden")
        ]
        let expectedCleared = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "new-checkout", liveValue: .bool(true), detail: "Reason: resolved by remote")
        ]
        var iterator = sut.changes.makeAsyncIterator()

        sut.setOverride(override, forKey: "new-checkout")
        let setChange: Void? = await iterator.next()
        let actualOverridden = sut.flags()
        sut.clearOverride(forKey: "new-checkout")
        let clearChange: Void? = await iterator.next()
        let actualCleared = sut.flags()

        #expect(setChange != nil)
        #expect(actualOverridden == expectedOverridden)
        #expect(clearChange != nil)
        #expect(actualCleared == expectedCleared)
    }

    @Test("Replacing an override with another yields a change, though the row's live value and reason stay")
    func overrideReplaced() async throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout)])
        let first = FeatureFlagValue.bool(false)
        let second = FeatureFlagValue.bool(true)
        var iterator = sut.changes.makeAsyncIterator()
        sut.setOverride(first, forKey: "new-checkout")
        _ = await iterator.next()

        sut.setOverride(second, forKey: "new-checkout")
        let actual: Void? = await iterator.next()

        #expect(actual != nil)
        #expect(sut.currentValue(forKey: "new-checkout") == second)
    }

    @Test("Locking a listed flag yields a change, and the row then says it is locked")
    func flagLocked() async throws {
        let retries = FeatureFlags.FeatureFlag("retries", default: 1)
        let client = FlagClient(vendor: StaticVendor(["retries": .int(3)]))
        let sut = try FlagClientProvider(client: client, entries: [.flag(retries)])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "retries", liveValue: .number(3), detail: "Reason: locked while its feature runs")
        ]
        var iterator = sut.changes.makeAsyncIterator()

        client.lock(retries)
        let change: Void? = await iterator.next()

        #expect(change != nil)
        #expect(sut.flags() == expected)
    }

    @Test("Tripping a breaker that guards a listed flag yields a change, and the row then says so")
    func breakerTripped() async throws {
        let payments = CircuitBreaker("payments")
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false).guarded(by: payments, whenTripped: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout)])
        let expected = [
            DebugDrawerFeatureFlagsPlugin.FeatureFlag(key: "new-checkout", liveValue: .bool(false), detail: "Reason: a circuit breaker is tripped")
        ]
        var iterator = sut.changes.makeAsyncIterator()

        client.trip(payments)
        let change: Void? = await iterator.next()

        #expect(change != nil)
        #expect(sut.flags() == expected)
    }

    @Test("Changes that leave every row as it was yield nothing, and the stream finishes when every source does")
    func unchangedRowsYieldNothing() async throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("remote")
            .changes.willReturn(["new-checkout", "new-checkout"].async.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.bool(true))
        let overrides = MockOverrideStore()
        given(overrides)
            .changes.willReturn(["new-checkout"].async.eraseToAnyAsyncSequence())
            .value(forKey: .any).willReturn(nil)
        let locks = MockLockStore()
        given(locks)
            .changes.willReturn([LockKey(flagKey: "new-checkout", targetingKey: nil)].async.eraseToAnyAsyncSequence())
            .value(for: .any).willReturn(nil)
        let breakers = MockCircuitBreakerStore()
        given(breakers).changes.willReturn(["payments"].async.eraseToAnyAsyncSequence())
        let client = FlagClient(vendor: vendor, overrides: overrides, locks: locks, breakers: breakers)
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout)])
        let expected = 0

        var actual = 0
        for await _ in sut.changes {
            actual += 1
        }

        #expect(actual == expected)
    }

    @Test("Cancelling the stream's iteration stops listening to the vendors")
    func cancellingStopsListening() async throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let heardChange = SingleValueSubject<Void>()
        let stoppedListening = SingleValueSubject<Void>()
        let (vendorChanges, vendorContinuation) = AsyncStream<String>.makeStream()
        vendorContinuation.onTermination = { _ in try? stoppedListening.send() }
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("remote")
            .changes.willReturn(vendorChanges.eraseToAnyAsyncSequence())
            .resolve(.any, in: .any).willReturn(.bool(true))
        let sut = try FlagClientProvider(client: FlagClient(vendor: vendor), entries: [.flag(newCheckout)])
        let override = FeatureFlagValue.bool(false)
        let changes = sut.changes
        let iteration = Task {
            for await _ in changes {
                try? heardChange.send()
            }
        }
        // A change heard means the stream is reading its sources, the vendor's among them.
        sut.setOverride(override, forKey: "new-checkout")
        try await heardChange.execute()

        iteration.cancel()

        // Returns once the vendor's changes are no longer read; hangs, and so fails the time limit,
        // while anything still reads them.
        try await stoppedListening.execute()
        await iteration.value
    }

    @Test("Each read of changes is a stream of its own, so a new one yields after an earlier one ended")
    func newStreamPerRead() async throws {
        let newCheckout = FeatureFlags.FeatureFlag("new-checkout", default: false)
        let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let sut = try FlagClientProvider(client: client, entries: [.flag(newCheckout)])
        let override = FeatureFlagValue.bool(false)
        let ended = Task {
            for await _ in sut.changes {}
        }
        ended.cancel()
        await ended.value
        var iterator = sut.changes.makeAsyncIterator()

        sut.setOverride(override, forKey: "new-checkout")
        let actual: Void? = await iterator.next()

        #expect(actual != nil)
    }
}
#endif
