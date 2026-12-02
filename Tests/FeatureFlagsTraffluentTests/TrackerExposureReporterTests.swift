// Each test is self-contained: it builds its own values and states its own expectations, so it
// can be copied into another file and still run. Nothing here is shared but the imports.
//
// No test sleeps: withRecordingTracker finishes its tracker before it returns the records, and a
// tracker's `finish()` waits for its worker, so every event tracked by then has its record.

import EventMacros
import FeatureFlags
import FeatureFlagsTraffluent
import TrackerTesting
import Trackers
import Testing

@Suite("TrackerExposureReporter", .timeLimit(.minutes(1)))
struct TrackerExposureReporterTests {
    @Test("An exposure is tracked as one flag_exposed event with its key, value, reason, kind and targeting key")
    func tracksOneEvent() async throws {
        let exposure = Exposure(
            key: "new-checkout",
            value: .bool(true),
            reason: .resolved(by: "remote"),
            kind: .flag,
            targetingKey: "user-1"
        )
        let expectedNames = ["flag_exposed"]
        let expectedKey = "new-checkout"
        let expectedValue = FlagValue.bool(true)
        let expectedReason = FlagExposed.Reason.resolved
        let expectedVendor: String? = "remote"
        let expectedErrorCode: FlagExposed.ErrorCode? = nil
        let expectedKind = FlagExposed.Kind.flag
        let expectedTargetingKey: String? = "user-1"

        let recording = await withRecordingTracker { tracker in
            TrackerExposureReporter(tracker: tracker).report(exposure)
        }
        let record = try #require(recording.records.first)
        let actual = try #require(record.event as? FlagExposed)

        #expect(recording.names == expectedNames)
        #expect(actual.key == expectedKey)
        #expect(actual.value == expectedValue)
        #expect(actual.reason == expectedReason)
        #expect(actual.vendor == expectedVendor)
        #expect(actual.errorCode == expectedErrorCode)
        #expect(actual.kind == expectedKind)
        #expect(actual.targetingKey.flatMap(record.reveal) == expectedTargetingKey)
    }

    @Test("An error reason gives its code and no vendor; an anonymous subject gives no targeting key")
    func errorReason() async throws {
        let exposure = Exposure(key: "layout", value: .string("control"), reason: .error(.typeMismatch), kind: .experiment, targetingKey: nil)
        let expectedReason = FlagExposed.Reason.error
        let expectedErrorCode: FlagExposed.ErrorCode? = .typeMismatch
        let expectedVendor: String? = nil
        let expectedKind = FlagExposed.Kind.experiment

        let recording = await withRecordingTracker { tracker in
            TrackerExposureReporter(tracker: tracker).report(exposure)
        }
        let actual = try #require(recording.events(of: FlagExposed.self).first)

        #expect(actual.reason == expectedReason)
        #expect(actual.errorCode == expectedErrorCode)
        #expect(actual.vendor == expectedVendor)
        #expect(actual.kind == expectedKind)
        #expect(actual.targetingKey == nil)
    }

    @Test("Each reason is tracked as its own case", arguments: [
        (FlagEvaluation<FlagValue>.Reason.circuitBreaker, FlagExposed.Reason.circuitBreaker, FlagExposed.ErrorCode?.none),
        (.override, .override, nil),
        (.locked, .locked, nil),
        (.default, .default, nil),
        (.error(.vendorNotReady), .error, .vendorNotReady),
        (.error(.vendorFailure), .error, .vendorFailure)
    ])
    func reasons(
        reason: FlagEvaluation<FlagValue>.Reason,
        expectedReason: FlagExposed.Reason,
        expectedCode: FlagExposed.ErrorCode?
    ) async throws {
        let exposure = Exposure(key: "limit", value: .int(1), reason: reason, kind: .flag, targetingKey: nil)

        let recording = await withRecordingTracker { tracker in
            TrackerExposureReporter(tracker: tracker).report(exposure)
        }
        let actual = try #require(recording.events(of: FlagExposed.self).first)

        #expect(actual.reason == expectedReason)
        #expect(actual.errorCode == expectedCode)
        #expect(actual.vendor == nil)
    }

    @Test("An exposure equal to the last one for its key and targeting key is tracked once")
    func dedupesRepeats() async {
        let exposure = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: "user-1")
        let expected = 1

        let recording = await withRecordingTracker { tracker in
            let sut = TrackerExposureReporter(tracker: tracker)
            sut.report(exposure)
            sut.report(exposure)
            sut.report(exposure)
        }
        let actual = recording.records.count

        #expect(actual == expected)
    }

    @Test("A different value, reason, kind or targeting key is tracked again")
    func differentExposuresTrackAgain() async {
        let first = Exposure(key: "limit", value: .int(1), reason: .default, kind: .flag, targetingKey: "user-1")
        let otherValue = Exposure(key: "limit", value: .int(2), reason: .default, kind: .flag, targetingKey: "user-1")
        let otherReason = Exposure(key: "limit", value: .int(2), reason: .override, kind: .flag, targetingKey: "user-1")
        let otherKind = Exposure(key: "limit", value: .int(2), reason: .override, kind: .experiment, targetingKey: "user-1")
        let otherSubject = Exposure(key: "limit", value: .int(2), reason: .override, kind: .experiment, targetingKey: "user-2")
        let anonymous = Exposure(key: "limit", value: .int(2), reason: .override, kind: .experiment, targetingKey: nil)
        let expected = 6

        let recording = await withRecordingTracker { tracker in
            let sut = TrackerExposureReporter(tracker: tracker)
            for exposure in [first, otherValue, otherReason, otherKind, otherSubject, anonymous] {
                sut.report(exposure)
            }
        }
        let actual = recording.records.count

        #expect(actual == expected)
    }

    @Test("Dedupe compares with the last exposure of the subject, so a value that returns is tracked again")
    func returningValueTracksAgain() async {
        let on = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: nil)
        let off = Exposure(key: "new-checkout", value: .bool(false), reason: .default, kind: .flag, targetingKey: nil)
        let other = Exposure(key: "dark-mode", value: .bool(true), reason: .default, kind: .flag, targetingKey: nil)
        let expected: [FlagValue] = [.bool(true), .bool(true), .bool(false), .bool(true)]

        let recording = await withRecordingTracker { tracker in
            let sut = TrackerExposureReporter(tracker: tracker)
            for exposure in [on, other, on, off, on] {
                sut.report(exposure)
            }
        }
        let actual = recording.events(of: FlagExposed.self).map(\.value)

        #expect(actual == expected)
    }

    @Test("Copies of a reporter share what was tracked last")
    func copiesShareState() async {
        let exposure = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: nil)
        let expected = 1

        let recording = await withRecordingTracker { tracker in
            let sut = TrackerExposureReporter(tracker: tracker)
            let copy = sut
            sut.report(exposure)
            copy.report(exposure)
        }
        let actual = recording.records.count

        #expect(actual == expected)
    }

    @Test("A client's repeated reads of one flag track one event, and a changed value another")
    func throughFlagClient() async {
        let vendor = StaticVendor(["new-checkout": .bool(false)])
        let flag = FeatureFlag("new-checkout", default: false)
        let expected: [FlagValue] = [.bool(false), .bool(true)]

        let recording = await withRecordingTracker { tracker in
            let sut = FlagClient(vendor: vendor, reporter: TrackerExposureReporter(tracker: tracker))
            _ = sut.value(of: flag)
            _ = sut.value(of: flag)
            vendor.updateValue(.bool(true), forKey: "new-checkout")
            _ = sut.value(of: flag)
            _ = sut.value(of: flag)
        }
        let actual = recording.events(of: FlagExposed.self).map(\.value)

        #expect(actual == expected)
    }

    @Test("A record whose sensitive values are redacted doesn't reveal the targeting key")
    func redactedTargetingKey() async throws {
        let exposure = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: "user-1")

        let recording = await withRecordingTracker { tracker in
            TrackerExposureReporter(tracker: tracker).report(exposure)
        }
        let tracked = try #require(recording.records.first)
        // A record made outside a tracker is one a redacting destination would be given.
        let redacted = EventRecord(event: tracked.event, timestamp: tracked.timestamp, sourceLocation: nil)
        let event = try #require(redacted.event as? FlagExposed)
        let targetingKey = try #require(event.targetingKey)
        let actual = redacted.reveal(targetingKey)

        #expect(actual == nil)
    }

    @Test("An exposure reported after the tracker finished is dropped, not tracked")
    func finishedTrackerDrops() async {
        let tracker = Tracker()
        let sut = TrackerExposureReporter(tracker: tracker)
        let exposure = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: nil)
        let expected = 0
        await tracker.finish()

        sut.report(exposure)
        var actual = 0
        for await _ in tracker.records {
            actual += 1
        }

        #expect(actual == expected)
    }

    @Test("The event's schema names it flag_exposed, collected for experiments, with its seven properties")
    func schema() {
        let expectedName = "flag_exposed"
        let expectedCategory = ConsentCategory("experiments")
        let expectedProperties = ["key", "value", "reason", "vendor", "errorCode", "kind", "targetingKey"]

        let actual = FlagExposed.schema

        #expect(actual.name == expectedName)
        #expect(actual.consentCategory == expectedCategory)
        #expect(FlagExposed.consentCategory == expectedCategory)
        #expect(actual.properties.map(\.name) == expectedProperties)
    }
}
