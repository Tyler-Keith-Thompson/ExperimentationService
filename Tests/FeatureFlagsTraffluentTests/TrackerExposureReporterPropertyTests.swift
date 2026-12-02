// Property tests against a naive reference: a dictionary of the last exposure tracked for each
// key and targeting key. Each test is self-contained.

import FeatureFlags
import FeatureFlagsTraffluent
import PropertyBased
import TrackerTesting
import Testing

@Suite("TrackerExposureReporter: properties", .timeLimit(.minutes(1)))
struct TrackerExposureReporterPropertyTests {
    @Test("The events tracked are the exposures that differ from their subject's last tracked one, in order")
    func matchesLastPerSubject() async {
        let exposure = zip(
            Gen.element(of: ["a", "b"]).map { $0! },
            Gen.bool(),
            Gen.element(of: [FlagEvaluation<FlagValue>.Reason.default, .override]).map { $0! },
            Gen.element(of: [nil, "user-1", "user-2"]).map { $0! }
        ).map { key, value, reason, targetingKey in
            Exposure(key: key, value: .bool(value), reason: reason, kind: .flag, targetingKey: targetingKey)
        }
        await propertyCheck(count: 100, input: exposure.array(of: 0 ... 10)) { exposures in
            // Naive: walk the exposures, keeping the last one tracked per key and targeting key.
            var last: [String: Exposure] = [:]
            var expected: [Exposure] = []
            for exposure in exposures {
                let subject = "\(exposure.key)|\(exposure.targetingKey ?? "<none>")"
                if last[subject] != exposure {
                    last[subject] = exposure
                    expected.append(exposure)
                }
            }

            let recording = await withRecordingTracker { tracker in
                let sut = TrackerExposureReporter(tracker: tracker)
                for exposure in exposures {
                    sut.report(exposure)
                }
            }
            let actual = recording.records.compactMap { record -> Exposure? in
                guard let event = record.event as? FlagExposed, case .bool = event.value else { return nil }
                return Exposure(
                    key: event.key,
                    value: event.value,
                    reason: event.reason == .override ? .override : .default,
                    kind: .flag,
                    targetingKey: event.targetingKey.flatMap(record.reveal)
                )
            }

            #expect(actual == expected)
        }
    }
}
