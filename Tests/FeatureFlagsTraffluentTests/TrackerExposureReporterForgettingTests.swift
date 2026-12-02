// Each test is self-contained: it builds its own values and states its own expectations, so it
// can be copied into another file and still run. Nothing here is shared but the imports.
//
// No test sleeps. A grant changes the consent's status before it returns, and reaches the tracker's
// worker in order with the events tracked around it. A tracker's `flush()` waits for its worker,
// so the session enricher has seen every event tracked before it; `finish()` waits too, and ends
// the records, which are buffered until read.

import Events
import FeatureFlags
import FeatureFlagsTraffluent
import Foundation
import Sessions
import Synchronization
import TrackerTesting
import Trackers
import Testing

@Suite("TrackerExposureReporter: what it forgets", .timeLimit(.minutes(1)))
struct TrackerExposureReporterForgettingTests {
    @Test("Reads while experiments is denied, then the same read after it is granted, track one delivered event")
    func deniedThenGranted() async {
        let consent = Consent([ConsentCategory("experiments"): .denied])
        let tracker = Tracker(consent: consent)
        let sut = TrackerExposureReporter(tracker: tracker, consent: consent)
        let exposure = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: "user-1")
        let expected: [FlagValue] = [.bool(true)]

        sut.report(exposure)
        sut.report(exposure)
        consent.grant(ConsentCategory("experiments"))
        sut.report(exposure)
        sut.report(exposure)
        await tracker.finish()
        var actual: [FlagValue] = []
        for await record in tracker.records {
            if let event = record.event as? FlagExposed {
                actual.append(event.value)
            }
        }

        #expect(actual == expected)
    }

    @Test("With experiments granted from the start, equal reads track one event")
    func grantedFromTheStart() async {
        let consent = Consent([ConsentCategory("experiments"): .granted])
        let tracker = Tracker(consent: consent)
        let sut = TrackerExposureReporter(tracker: tracker, consent: consent)
        let exposure = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: nil)
        let expected = 1

        sut.report(exposure)
        sut.report(exposure)
        await tracker.finish()
        var actual = 0
        for await _ in tracker.records {
            actual += 1
        }

        #expect(actual == expected)
    }

    @Test("A read tracked while experiments was undecided is tracked again once it is granted, and only once")
    func undecidedThenGranted() async {
        let consent = Consent()
        let tracker = Tracker(consent: consent)
        let sut = TrackerExposureReporter(tracker: tracker, consent: consent)
        let exposure = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: nil)
        // The first was held, then delivered by the grant; the read after the grant is tracked
        // again, as the reporter can't tell a held exposure from one the hold dropped.
        let expected = 2

        sut.report(exposure)
        sut.report(exposure)
        consent.grant(ConsentCategory("experiments"))
        sut.report(exposure)
        sut.report(exposure)
        await tracker.finish()
        var actual = 0
        for await _ in tracker.records {
            actual += 1
        }

        #expect(actual == expected)
    }

    @Test("A read equal to one tracked in the session before is tracked again in a new session")
    func newSessionTracksAgain() async throws {
        let sessions = try Enricher.sessions(timeout: .seconds(60), kinds: [])
        let clock = Mutex(Date(timeIntervalSince1970: 0))
        let sut = TrackerExposureReporter { sessionChanges in
            Tracker(enrichers: [sessions, sessionChanges], now: { clock.withLock { $0 } })
        }
        let checkout = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: nil)
        let theme = Exposure(key: "theme", value: .string("dark"), reason: .default, kind: .flag, targetingKey: nil)
        let expectedKeys = ["new-checkout", "theme", "new-checkout"]
        let expectedSessionCount = 2

        sut.report(checkout)
        sut.report(checkout)
        await sut.tracker.flush()
        clock.withLock { $0 += 120 }
        // The first event after the timeout starts the new session, and the reporter forgets
        // once the tracker's worker reaches it.
        sut.report(theme)
        await sut.tracker.flush()
        sut.report(checkout)
        sut.report(checkout)
        await sut.tracker.finish()
        var actualKeys: [String] = []
        var actualSessions: [UUID?] = []
        for await record in sut.tracker.records {
            if let event = record.event as? FlagExposed {
                actualKeys.append(event.key)
                actualSessions.append(record.context[SessionKey.self])
            }
        }

        #expect(actualKeys == expectedKeys)
        #expect(Set(actualSessions.compactMap(\.self)).count == expectedSessionCount)
    }

    @Test("Within one session, events of that session don't make the reporter forget")
    func oneSessionTracksOnce() async throws {
        let sessions = try Enricher.sessions(timeout: .seconds(60), kinds: [])
        let sut = TrackerExposureReporter { sessionChanges in
            Tracker(enrichers: [sessions, sessionChanges], now: { Date(timeIntervalSince1970: 0) })
        }
        let checkout = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: nil)
        let theme = Exposure(key: "theme", value: .string("dark"), reason: .default, kind: .flag, targetingKey: nil)
        let expectedKeys = ["new-checkout", "theme"]

        // The theme's event reaches the session enricher between the two reads of the checkout
        // flag, in the same session.
        sut.report(checkout)
        sut.report(theme)
        await sut.tracker.flush()
        sut.report(checkout)
        await sut.tracker.finish()
        var actualKeys: [String] = []
        for await record in sut.tracker.records {
            if let event = record.event as? FlagExposed {
                actualKeys.append(event.key)
            }
        }

        #expect(actualKeys == expectedKeys)
    }

    @Test("A tracker without sessions never makes the reporter forget")
    func noSessionsNeverForgets() async {
        let sut = TrackerExposureReporter { sessionChanges in
            Tracker(enrichers: [sessionChanges])
        }
        let exposure = Exposure(key: "new-checkout", value: .bool(true), reason: .default, kind: .flag, targetingKey: nil)
        let expected = 1

        sut.report(exposure)
        await sut.tracker.flush()
        sut.report(exposure)
        await sut.tracker.finish()
        var actual = 0
        for await _ in sut.tracker.records {
            actual += 1
        }

        #expect(actual == expected)
    }

    @Test("A NaN value equals itself, so repeated reads of it track one event, as equal numbers, lists and structures do")
    func nanTracksOnce() async {
        let exposure = Exposure(key: "ratio", value: .double(.nan), reason: .default, kind: .flag, targetingKey: nil)
        let nested = Exposure(key: "ratios", value: .structure(["a": .list([.double(.nan)])]), reason: .default, kind: .flag, targetingKey: nil)
        let number = Exposure(key: "rate", value: .double(1.5), reason: .default, kind: .flag, targetingKey: nil)
        let structure = Exposure(
            key: "banner",
            value: .structure(["title": .string("Sale"), "tags": .list([.int(1), .int(2)])]),
            reason: .default,
            kind: .flag,
            targetingKey: nil
        )
        let expectedKeys = ["ratio", "ratios", "rate", "banner"]

        let recording = await withRecordingTracker { tracker in
            let sut = TrackerExposureReporter(tracker: tracker)
            for read in [exposure, exposure, nested, nested, number, number, structure, structure] {
                sut.report(read)
            }
        }
        let actual = recording.events(of: FlagExposed.self).map(\.key)

        #expect(actual == expectedKeys)
    }

    @Test("Values of the same shape that differ anywhere are tracked again", arguments: [
        (FlagValue.double(1.5), FlagValue.double(.nan)),
        (.list([.int(1)]), .list([.int(1), .int(2)])),
        (.list([.int(1)]), .list([.int(2)])),
        (.structure(["a": .int(1)]), .structure(["a": .int(1), "b": .int(2)])),
        (.structure(["a": .int(1)]), .structure(["b": .int(1)])),
        (.structure(["a": .int(1)]), .structure(["a": .int(2)])),
        (.list([]), .structure([:]))
    ])
    func differentValuesTrackAgain(first: FlagValue, second: FlagValue) async {
        let expected = [first, second]

        let recording = await withRecordingTracker { tracker in
            let sut = TrackerExposureReporter(tracker: tracker)
            sut.report(Exposure(key: "limit", value: first, reason: .default, kind: .flag, targetingKey: nil))
            sut.report(Exposure(key: "limit", value: second, reason: .default, kind: .flag, targetingKey: nil))
        }
        let actual = recording.events(of: FlagExposed.self).map(\.value)

        #expect(actual.count == expected.count)
    }
}
