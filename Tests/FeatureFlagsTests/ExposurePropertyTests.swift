// Property tests against a naive reference: every read that returns a value to app code is one
// exposure, in order, and inspection is none. Each test is self-contained.

import FeatureFlags
import Mockable
import ExperimentationServiceTestSupport
import PropertyBased
import Synchronization
import Testing

@Suite("FlagClient: exposure properties", .timeLimit(.minutes(1)))
struct ExposurePropertyTests {
    private enum Read: CaseIterable {
        case value, evaluation, variant, assignment
    }

    @Test("Each value and variant read reports one exposure, in order, and an evaluation none", .tags(.randomized))
    func readsMatchReference() async {
        let key = Gen.element(of: ["a", "b", "c"]).map { $0! }
        let values = zip(key, Gen.bool()).dictionary(ofAtMost: 0 ... 3)
        let read = zip(Gen.element(of: Read.allCases).map { $0! }, key, Gen.element(of: [nil, "user-1", "user-2"]).map { $0! })
        let reads = read.array(of: 0 ... 8)
        await propertyCheck(count: 300, input: values, reads) { values, reads in
            let reported = Mutex<[Exposure]>([])
            let reporter = MockExposureReporter()
            given(reporter).report(.any).willProduce { exposure in
                reported.withLock { $0.append(exposure) }
            }
            let sut = FlagClient(vendor: StaticVendor(values.mapValues(FlagValue.bool)), reporter: reporter)
            // Naive: the vendor's Boolean or false, for every read but an evaluation.
            let expected: [Exposure] = reads.compactMap { read, key, targetingKey in
                let value = values[key] ?? false
                let reason: FlagEvaluation<FlagValue>.Reason = values[key] == nil ? .default : .resolved(by: "StaticVendor")
                switch read {
                case .evaluation: return nil
                case .value: return Exposure(key: key, value: .bool(value), reason: reason, kind: .flag, targetingKey: targetingKey)
                case .variant, .assignment:
                    return Exposure(key: key, value: .bool(value), reason: reason, kind: .experiment, targetingKey: targetingKey)
                }
            }

            for (read, key, targetingKey) in reads {
                let context = EvaluationContext(targetingKey: targetingKey)
                switch read {
                case .value: _ = sut.value(of: FeatureFlag(key, default: false), in: context)
                case .evaluation: _ = sut.evaluation(of: FeatureFlag(key, default: false), in: context)
                case .variant: _ = sut.variant(of: Experiment(key, control: false), in: context)
                case .assignment: _ = sut.assignment(of: Experiment(key, control: false), in: context)
                }
            }
            let actual = reported.withLock { $0 }

            #expect(actual == expected)
        }
    }
}
