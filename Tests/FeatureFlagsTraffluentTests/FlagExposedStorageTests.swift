// Each test is self-contained: it builds its own values and states its own expectations, so it
// can be copied into another file and still run. Nothing here is shared but the imports.
//
// A store writes each record through the event's Codable conformance as CBOR, which is how
// destinations later read it back, so the round trip goes through a real SegmentStore in a
// directory of its own rather than through an encoder of the test's.

import EventMacros
import FeatureFlags
import FeatureFlagsTraffluent
import Foundation
import Persistence
import Trackers
import Testing

@Suite("FlagExposed: stored and read back", .timeLimit(.minutes(1)))
struct FlagExposedStorageTests {
    @Test("A null, a whole-number double and a structure each read back from a store as stored", arguments: [
        FlagValue.null,
        .double(2.0),
        .structure(["title": .string("Sale"), "count": .int(2), "ratio": .double(0.5), "tags": .list([.bool(true), .null])])
    ])
    func storeRoundTrip(value: FlagValue) async throws {
        let directory = NSTemporaryDirectory() + "FlagExposedStorageTests-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let exposure = Exposure(key: "banner", value: value, reason: .resolved(by: "remote"), kind: .experiment, targetingKey: "user-1")
        let expected = FlagExposed(exposure)
        let expectedTargetingKey: String? = "user-1"
        do {
            let earlier = try SegmentStore(events: [FlagExposed.self], directory: .init(directory))
            _ = earlier.append(EventRecord(event: expected, timestamp: Date(timeIntervalSince1970: 0), sourceLocation: nil))
        }

        let sut = try SegmentStore(events: [FlagExposed.self], directory: .init(directory))
        // Read through a tracker, whose records reveal the sensitive values the store kept.
        let tracker = Tracker(store: sut)
        await tracker.finish()
        var records: [EventRecord] = []
        for await record in tracker.records {
            records.append(record)
        }
        let recovered = try #require(records.first)
        let actual = try #require(recovered.event as? FlagExposed)

        #expect(actual.key == expected.key)
        #expect(actual.value == expected.value)
        #expect(actual.reason == expected.reason)
        #expect(actual.vendor == expected.vendor)
        #expect(actual.kind == expected.kind)
        #expect(actual.targetingKey.flatMap(recovered.reveal) == expectedTargetingKey)
    }
}
