// Property tests against a naive reference: a dictionary lookup with a fallback.
// Each test is self-contained; see FlagClientTests.swift.

import FeatureFlags
import Mockable
import ExperimentationServiceTestSupport
import PropertyBased
import Testing

@Suite("FlagClient: properties")
struct FlagClientPropertyTests {
    @Test("A Bool flag's value is the vendor's when it has one, else the default", .tags(.randomized))
    func matchesLookup() async {
        let key = Gen.element(of: ["a", "b", "c", "d", "e"]).map { $0! }
        let dictionaries = zip(key, Gen.bool()).dictionary(ofAtMost: 0 ... 5)
        let defaultValue = Gen.bool()
        await propertyCheck(count: 500, input: dictionaries, key, defaultValue) { values, key, defaultValue in
            let sut = FlagClient(vendor: StaticVendor(values.mapValues(FlagValue.bool)))
            let expected = FlagEvaluation(
                value: values[key] ?? defaultValue,
                reason: values[key] == nil ? .default : .resolved(by: "StaticVendor")
            )

            let actual = sut.evaluation(of: FeatureFlag(key, default: defaultValue))

            #expect(actual == expected)
        }
    }

    @Test("A Bool flag's value is the first vendor's answer of its type, else the default", .tags(.randomized))
    func vendorsMatchFirstMatch() async {
        let key = Gen.element(of: ["a", "b", "c"]).map { $0! }
        let answer = Gen.element(of: [FlagValue.bool(false), .bool(true), .string("true")]).map { $0! }
        let vendorValues = zip(key, answer).dictionary(ofAtMost: 0 ... 3).array(of: 0 ... 3)
        let defaultValue = Gen.bool()
        await propertyCheck(count: 500, input: vendorValues, key, defaultValue) { vendorValues, key, defaultValue in
            let sut = FlagClient(vendors: vendorValues.enumerated().map { index, values in
                StaticVendor(values, name: "vendor-\(index)")
            })
            // Naive: the last bool walking backwards is the first one; with none, any answer at all
            // is of the wrong type.
            let answers = vendorValues.map { $0[key] }
            var expected = FlagEvaluation(
                value: defaultValue,
                reason: answers.contains { $0 != nil } ? .error(.typeMismatch) : .default
            )
            for (index, answer) in answers.enumerated().reversed() {
                if case .bool(let value) = answer {
                    expected = FlagEvaluation(value: value, reason: .resolved(by: "vendor-\(index)"))
                }
            }

            let actual = sut.evaluation(of: FeatureFlag(key, default: defaultValue))

            #expect(actual == expected)
        }
    }

    @Test(
        "A Bool flag's reason after vendors that answer, have none, aren't ready or fail is the first answer's, else the first failure's",
        .tags(.randomized)
    )
    func vendorsMatchFirstAnswerElseFirstFailure() async {
        let outcome = Gen.element(of: [
            Result<FlagValue?, VendorError>.success(.bool(true)),
            .success(.bool(false)),
            .success(.string("true")),
            .success(nil),
            .failure(.notReady),
            .failure(.failed)
        ]).map { $0! }
        let outcomes = outcome.array(of: 0 ... 4)
        let defaultValue = Gen.bool()
        await propertyCheck(count: 300, input: outcomes, defaultValue) { outcomes, defaultValue in
            let vendors = outcomes.map { outcome in
                let vendor = MockVendor()
                switch outcome {
                case .success(let answer): given(vendor).resolve(.any, in: .any).willReturn(answer)
                case .failure(let error): given(vendor).resolve(.any, in: .any).willThrow(error)
                }
                given(vendor).name.willReturn("vendor")
                return vendor
            }
            let sut = FlagClient(vendors: vendors)
            // Naive: every vendor's code, in order, then the first bool answer if there is one,
            // else the first code, else the default.
            let codes: [FlagEvaluation<Bool>.ErrorCode?] = outcomes.map { outcome in
                switch outcome {
                case .success(.string): .typeMismatch
                case .success: nil
                case .failure(.notReady): .vendorNotReady
                case .failure(.failed): .vendorFailure
                }
            }
            let bools = outcomes.compactMap { outcome -> Bool? in
                if case .success(.bool(let value)) = outcome { value } else { nil }
            }
            let expected = if let value = bools.first {
                FlagEvaluation(value: value, reason: .resolved(by: "vendor"))
            } else if let code = codes.compactMap({ $0 }).first {
                FlagEvaluation(value: defaultValue, reason: .error(code))
            } else {
                FlagEvaluation(value: defaultValue, reason: .default)
            }

            let actual = sut.evaluation(of: FeatureFlag("limit", default: defaultValue))

            #expect(actual == expected)
        }
    }

    @Test("A Bool flag's value is its override, else the vendor's, else the default", .tags(.randomized))
    func overrideMatchesLookup() async {
        let key = Gen.element(of: ["a", "b", "c", "d", "e"]).map { $0! }
        let dictionaries = zip(key, Gen.bool()).dictionary(ofAtMost: 0 ... 5)
        let defaultValue = Gen.bool()
        await propertyCheck(count: 500, input: dictionaries, dictionaries, key, defaultValue) { overrides, values, key, defaultValue in
            let sut = FlagClient(
                vendor: StaticVendor(values.mapValues(FlagValue.bool)),
                overrides: InMemoryOverrideStore(overrides.mapValues(FlagValue.bool))
            )
            let expected: FlagEvaluation<Bool> = if let override = overrides[key] {
                FlagEvaluation(value: override, reason: .override)
            } else if let value = values[key] {
                FlagEvaluation(value: value, reason: .resolved(by: "StaticVendor"))
            } else {
                FlagEvaluation(value: defaultValue, reason: .default)
            }

            let actual = sut.evaluation(of: FeatureFlag(key, default: defaultValue))

            #expect(actual == expected)
        }
    }

    @Test("A Bool flag's value is its override, else its lock, else the vendor's, else the default", .tags(.randomized))
    func lockMatchesLookup() async {
        let key = Gen.element(of: ["a", "b", "c", "d", "e"]).map { $0! }
        let dictionaries = zip(key, Gen.bool()).dictionary(ofAtMost: 0 ... 5)
        let lockedValue = Gen.element(of: [LockedValue.default, .value(.bool(false)), .value(.bool(true))]).map { $0! }
        let locked = zip(key, lockedValue).dictionary(ofAtMost: 0 ... 5)
        let defaultValue = Gen.bool()
        await propertyCheck(count: 500, input: dictionaries, locked, dictionaries, key, defaultValue) { overrides, locks, values, key, defaultValue in
            let sut = FlagClient(
                vendor: StaticVendor(values.mapValues(FlagValue.bool)),
                overrides: InMemoryOverrideStore(overrides.mapValues(FlagValue.bool)),
                locks: InMemoryLockStore(Dictionary(uniqueKeysWithValues: locks.map { (LockKey(flagKey: $0.key), $0.value) }))
            )
            let expected: FlagEvaluation<Bool> = if let override = overrides[key] {
                FlagEvaluation(value: override, reason: .override)
            } else if let locked = locks[key] {
                FlagEvaluation(value: locked == .default ? defaultValue : locked == .value(.bool(true)), reason: .locked)
            } else if let value = values[key] {
                FlagEvaluation(value: value, reason: .resolved(by: "StaticVendor"))
            } else {
                FlagEvaluation(value: defaultValue, reason: .default)
            }

            let actual = sut.evaluation(of: FeatureFlag(key, default: defaultValue))

            #expect(actual == expected)
        }
    }

    @Test(
        "A Bool flag's value is a tripped breaker's off value, else its override, else its lock, else the vendor's, else the default",
        .tags(.randomized)
    )
    func breakerMatchesLookup() async {
        let key = Gen.element(of: ["a", "b", "c", "d", "e"]).map { $0! }
        let dictionaries = zip(key, Gen.bool()).dictionary(ofAtMost: 0 ... 5)
        let lockedValue = Gen.element(of: [LockedValue.default, .value(.bool(false)), .value(.bool(true))]).map { $0! }
        let locked = zip(key, lockedValue).dictionary(ofAtMost: 0 ... 5)
        let breakerName = Gen.element(of: ["p", "q", "r"]).map { $0! }
        let tripped = breakerName.set(ofAtMost: 0 ... 3)
        let defaultValue = Gen.bool()
        await propertyCheck(
            count: 500,
            input: tripped, dictionaries, locked, dictionaries, key, defaultValue, Gen.bool(), Gen.bool()
        ) { tripped, overrides, locks, values, key, defaultValue, offP, offQ in
            let sut = FlagClient(
                vendor: StaticVendor(values.mapValues(FlagValue.bool)),
                overrides: InMemoryOverrideStore(overrides.mapValues(FlagValue.bool)),
                locks: InMemoryLockStore(Dictionary(uniqueKeysWithValues: locks.map { (LockKey(flagKey: $0.key), $0.value) })),
                breakers: InMemoryCircuitBreakerStore(tripped: Set(tripped.map { CircuitBreaker($0) }))
            )
            let flag = FeatureFlag(key, default: defaultValue)
                .guarded(by: CircuitBreaker("p"), whenTripped: offP)
                .guarded(by: CircuitBreaker("q"), whenTripped: offQ)
            let expected: FlagEvaluation<Bool> = if tripped.contains("p") {
                FlagEvaluation(value: offP, reason: .circuitBreaker)
            } else if tripped.contains("q") {
                FlagEvaluation(value: offQ, reason: .circuitBreaker)
            } else if let override = overrides[key] {
                FlagEvaluation(value: override, reason: .override)
            } else if let locked = locks[key] {
                FlagEvaluation(value: locked == .default ? defaultValue : locked == .value(.bool(true)), reason: .locked)
            } else if let value = values[key] {
                FlagEvaluation(value: value, reason: .resolved(by: "StaticVendor"))
            } else {
                FlagEvaluation(value: defaultValue, reason: .default)
            }

            let actual = sut.evaluation(of: flag)

            #expect(actual == expected)
        }
    }

    @Test("An Int flag holds any whole number the vendor answers", .tags(.randomized))
    func intRoundTrip() async {
        let number = Gen.int(in: Int.min ... Int.max)
        await propertyCheck(count: 500, input: number) { number in
            let sut = FlagClient(vendor: StaticVendor(["limit": .int(number)]))
            let expected = number

            let actual = sut.value(of: FeatureFlag("limit", default: 0))

            #expect(actual == expected)
        }
    }
}
