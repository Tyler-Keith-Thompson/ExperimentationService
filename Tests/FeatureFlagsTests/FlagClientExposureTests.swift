// Each test is self-contained: it builds its own values and states its own expectations, so it
// can be copied into another file and still run. Nothing here is shared but the imports.
//
// No test sleeps. A stream's first element is requested before the vendor changes, which
// subscribes it to the vendor's changes, and each later element is awaited before the reports are
// read, so every report a test expects has been made by then.

import Afluent
import FeatureFlags
import Mockable
import Synchronization
import Testing

@Suite("FlagClient: exposures", .timeLimit(.minutes(1)))
struct FlagClientExposureTests {
    @Test("value(of:) reports one flag exposure with the value, reason and targeting key")
    func valueReportsOne() {
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]), reporter: reporter)
        let context = EvaluationContext(targetingKey: "user-1")
        let expected = Exposure(
            key: "new-checkout",
            value: .bool(true),
            reason: .resolved(by: "StaticVendor"),
            kind: .flag,
            targetingKey: "user-1"
        )

        _ = sut.value(of: FeatureFlag("new-checkout", default: false), in: context)

        verify(reporter).report(.value(expected)).called(.once)
        verify(reporter).report(.any).called(.once)
    }

    @Test("variant(of:) reports one experiment exposure with the variant as the vendor answers it")
    func variantReportsOne() {
        enum CheckoutLayout: String, Codable, FlagValueConvertible { case control, stepped }
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let sut = FlagClient(vendor: StaticVendor(["checkout-layout": .string("stepped")]), reporter: reporter)
        let expected = Exposure(
            key: "checkout-layout",
            value: .string("stepped"),
            reason: .resolved(by: "StaticVendor"),
            kind: .experiment,
            targetingKey: nil
        )

        _ = sut.variant(of: Experiment("checkout-layout", control: CheckoutLayout.control))

        verify(reporter).report(.value(expected)).called(.once)
        verify(reporter).report(.any).called(.once)
    }

    @Test("assignment(of:) reports one experiment exposure")
    func assignmentReportsOne() {
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let sut = FlagClient(vendor: StaticVendor([:]), reporter: reporter)
        let expected = Exposure(key: "price", value: .int(5), reason: .default, kind: .experiment, targetingKey: "user-2")

        _ = sut.assignment(of: Experiment("price", control: 5), in: EvaluationContext(targetingKey: "user-2"))

        verify(reporter).report(.value(expected)).called(.once)
        verify(reporter).report(.any).called(.once)
    }

    @Test("lock(_:in:) reports one flag exposure of the value the feature starts with")
    func lockReportsOne() {
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(3)]), reporter: reporter)
        let expected = Exposure(key: "limit", value: .int(3), reason: .locked, kind: .flag, targetingKey: nil)

        sut.lock(FeatureFlag("limit", default: 0))

        verify(reporter).report(.value(expected)).called(.once)
        verify(reporter).report(.any).called(.once)
    }

    @Test("evaluation(of:) reports nothing")
    func evaluationReportsNothing() {
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]), reporter: reporter)

        _ = sut.evaluation(of: FeatureFlag("new-checkout", default: false))

        verify(reporter).report(.any).called(.never)
    }

    @Test("A client with no reporter reads values as before and holds no reporter")
    func noReporter() {
        let sut = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
        let expected = true

        let actual = sut.value(of: FeatureFlag("new-checkout", default: false))

        #expect(actual == expected)
        #expect(sut.reporter == nil)
    }

    @Test("An override, a tripped breaker and a failing vendor each give their reason")
    func reasons() {
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let failing = MockVendor()
        given(failing)
            .name.willReturn("failing")
            .resolve(.any, in: .any).willThrow(VendorError.notReady)
        let sut = FlagClient(vendor: failing, reporter: reporter)
        let breaker = CircuitBreaker("payments")
        try? sut.setOverride(.string("blue"), for: FeatureFlag("theme", default: "red"))
        sut.trip(breaker)
        let expectedOverride = Exposure(key: "theme", value: .string("blue"), reason: .override, kind: .flag, targetingKey: nil)
        let expectedBreaker = Exposure(key: "pay", value: .bool(false), reason: .circuitBreaker, kind: .flag, targetingKey: nil)
        let expectedError = Exposure(key: "limit", value: .int(1), reason: .error(.vendorNotReady), kind: .flag, targetingKey: nil)

        _ = sut.value(of: FeatureFlag("theme", default: "red"))
        _ = sut.value(of: FeatureFlag("pay", default: true).guarded(by: breaker, whenTripped: false))
        _ = sut.value(of: FeatureFlag("limit", default: 1))

        verify(reporter).report(.value(expectedOverride)).called(.once)
        verify(reporter).report(.value(expectedBreaker)).called(.once)
        verify(reporter).report(.value(expectedError)).called(.once)
        verify(reporter).report(.any).called(3)
    }

    @Test("A vendor that failed and one that answered with another type each give their code")
    func errorCodes() {
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let failing = MockVendor()
        given(failing)
            .name.willReturn("failing")
            .resolve(.any, in: .any).willThrow(VendorError.failed)
        let mismatched = StaticVendor(["count": .string("three")])
        let failingClient = FlagClient(vendor: failing, reporter: reporter)
        let mismatchedClient = FlagClient(vendor: mismatched, reporter: reporter)
        let expectedFailure = Exposure(key: "limit", value: .int(1), reason: .error(.vendorFailure), kind: .flag, targetingKey: nil)
        let expectedMismatch = Exposure(key: "count", value: .int(0), reason: .error(.typeMismatch), kind: .flag, targetingKey: nil)

        _ = failingClient.value(of: FeatureFlag("limit", default: 1))
        _ = mismatchedClient.value(of: FeatureFlag("count", default: 0))

        verify(reporter).report(.value(expectedFailure)).called(.once)
        verify(reporter).report(.value(expectedMismatch)).called(.once)
        verify(reporter).report(.any).called(2)
    }

    @Test("A Codable value is reported as the JSON it reads as")
    func codableValue() {
        struct Banner: Codable, Hashable, FlagValueConvertible {
            let title: String
            let count: Int
        }
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let sut = FlagClient(vendors: [], reporter: reporter)
        let expected = Exposure(
            key: "banner",
            value: .structure(["title": .string("Sale"), "count": .int(2)]),
            reason: .default,
            kind: .flag,
            targetingKey: nil
        )

        _ = sut.value(of: FeatureFlag("banner", default: Banner(title: "Sale", count: 2)))

        verify(reporter).report(.value(expected)).called(.once)
    }

    @Test("A value no FlagValue holds is reported as null rather than left out")
    func unwritableValue() {
        struct Ratio: Codable, FlagValueConvertible {
            let value: Double
        }
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let sut = FlagClient(vendors: [], reporter: reporter)
        let expected = Exposure(key: "ratio", value: .null, reason: .default, kind: .flag, targetingKey: nil)

        _ = sut.value(of: FeatureFlag("ratio", default: Ratio(value: .nan)))

        verify(reporter).report(.value(expected)).called(.once)
        verify(reporter).report(.any).called(.once)
    }

    @Test("values(of:) reports each value it emits, and nothing for a change that emits nothing")
    func valuesReportEachElement() async throws {
        let reported = Mutex<[Exposure]>([])
        let reporter = MockExposureReporter()
        given(reporter).report(.any).willProduce { exposure in
            reported.withLock { $0.append(exposure) }
        }
        // The vendor answers 1, 1, then 2, one answer for each evaluation, whenever the stream
        // makes it: the second change leaves the value as it was, whatever the scheduling.
        let changes = PassthroughSubject<String>()
        let vendor = MockVendor()
        given(vendor)
            .name.willReturn("MockVendor")
            .changes.willReturn(changes.eraseToAnyAsyncSequence())
            .resolve(.value("limit"), in: .any).willReturn(.int(1))
            .resolve(.value("limit"), in: .any).willReturn(.int(1))
            .resolve(.value("limit"), in: .any).willReturn(.int(2))
        let sut = FlagClient(vendor: vendor, reporter: reporter)
        let expected = [
            Exposure(key: "limit", value: .int(1), reason: .resolved(by: "MockVendor"), kind: .flag, targetingKey: nil),
            Exposure(key: "limit", value: .int(2), reason: .resolved(by: "MockVendor"), kind: .flag, targetingKey: nil)
        ]
        var iterator = sut.values(of: FeatureFlag("limit", default: 0)).makeAsyncIterator()
        _ = try await iterator.next()

        changes.send("limit")
        changes.send("limit")
        _ = try await iterator.next()
        let actual = reported.withLock { $0 }

        #expect(actual == expected)
    }

    @Test("Building values(of:) without iterating it reports nothing")
    func valuesNotIteratedReportsNothing() {
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let sut = FlagClient(vendor: StaticVendor(["limit": .int(1)]), reporter: reporter)

        _ = sut.values(of: FeatureFlag("limit", default: 0))

        verify(reporter).report(.any).called(.never)
    }

    @Test("A consumer cancelled after the first value reports nothing for a later change")
    func valuesCancelledReportsNothingMore() async throws {
        let reporter = MockExposureReporter(policy: .relaxedVoid)
        let vendor = StaticVendor(["limit": .int(1)])
        let sut = FlagClient(vendor: vendor, reporter: reporter)
        let flag = FeatureFlag("limit", default: 0)
        let firstValue = SingleValueSubject<Void>()
        let consumer = Task {
            for try await _ in sut.values(of: flag) {
                try? firstValue.send()
            }
        }
        try await firstValue.execute()

        consumer.cancel()
        _ = await consumer.result
        vendor.updateValue(.int(2), forKey: "limit")

        verify(reporter).report(.any).called(.once)
    }

    @Test("variants(of:) reports each variant it emits as an experiment exposure")
    func variantsReportEachElement() async throws {
        let reported = Mutex<[Exposure]>([])
        let reporter = MockExposureReporter()
        given(reporter).report(.any).willProduce { exposure in
            reported.withLock { $0.append(exposure) }
        }
        let vendor = StaticVendor([:])
        let sut = FlagClient(vendor: vendor, reporter: reporter)
        let expected = [
            Exposure(key: "layout", value: .string("a"), reason: .default, kind: .experiment, targetingKey: "user-3"),
            Exposure(key: "layout", value: .string("b"), reason: .resolved(by: "StaticVendor"), kind: .experiment, targetingKey: "user-3")
        ]
        let context = EvaluationContext(targetingKey: "user-3")
        var iterator = sut.variants(of: Experiment("layout", control: "a"), in: context).makeAsyncIterator()
        _ = try await iterator.next()

        vendor.updateValue(.string("b"), forKey: "layout")
        _ = try await iterator.next()
        let actual = reported.withLock { $0 }

        #expect(actual == expected)
    }
}
