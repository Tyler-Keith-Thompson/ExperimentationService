// Property tests of locks kept per subject, against a naive reference: a dictionary by flag key
// and targeting key. Each test is self-contained; see FlagClientTests.swift.

import FeatureFlags
import ExperimentationServiceTestSupport
import Mockable
import PropertyBased
import Synchronization
import Testing

@Suite("FlagClient: locks per subject, properties")
struct FlagClientSubjectLockPropertyTests {
    @Test(
        "After any locks, unlocks, session ends and vendor changes, each subject's flag has its own lock, else the vendor's answer for it",
        .tags(.randomized)
    )
    func locksMatchReference() async {
        let flagKey = Gen.element(of: ["a", "b"]).map { $0! }
        let targetingKey = Gen.element(of: [nil, "user-1", "user-2", "user-3"]).map { $0! }
        let operation = zip(Gen.int(in: 0 ... 3), flagKey, targetingKey, Gen.bool())
        await propertyCheck(count: 300, input: operation.array(of: 0 ... 16)) { operations in
            // The vendor answers each subject with a Boolean of its own, which operations change.
            let answers = Mutex<[String?: Bool]>([:])
            let vendor = MockVendor()
            given(vendor)
                .name.willReturn("MockVendor")
                .resolve(.any, in: .any).willProduce { _, context in
                    answers.withLock { $0[context.targetingKey] }.map(FlagValue.bool)
                }
            let sut = FlagClient(vendor: vendor)
            // Naive: the value each lock was taken at, by flag and subject.
            var locked: [LockKey: Bool] = [:]
            var expectedAnswers: [String?: Bool] = [:]

            for (kind, flagKey, targetingKey, bool) in operations {
                let context = EvaluationContext(targetingKey: targetingKey)
                let flag = FeatureFlag(flagKey, default: false)
                let key = LockKey(flagKey: flagKey, targetingKey: targetingKey)
                switch kind {
                case 0:
                    sut.lock(flag, in: context)
                    locked[key] = locked[key] ?? expectedAnswers[targetingKey] ?? false
                case 1:
                    sut.unlock(flag, in: context)
                    locked[key] = nil
                case 2:
                    sut.unlockAll(in: context)
                    locked = locked.filter { $0.key.targetingKey != targetingKey }
                default:
                    answers.withLock { $0[targetingKey] = bool }
                    expectedAnswers[targetingKey] = bool
                }
            }

            for flagKey in ["a", "b"] {
                for targetingKey in [nil, "user-1", "user-2", "user-3"] as [String?] {
                    let expected: FlagEvaluation<Bool> = if let value = locked[LockKey(flagKey: flagKey, targetingKey: targetingKey)] {
                        FlagEvaluation(value: value, reason: .locked)
                    } else if let answer = expectedAnswers[targetingKey] {
                        FlagEvaluation(value: answer, reason: .resolved(by: "MockVendor"))
                    } else {
                        FlagEvaluation(value: false, reason: .default)
                    }

                    let actual = sut.evaluation(of: FeatureFlag(flagKey, default: false), in: EvaluationContext(targetingKey: targetingKey))

                    #expect(actual == expected)
                }
            }
        }
    }
}
