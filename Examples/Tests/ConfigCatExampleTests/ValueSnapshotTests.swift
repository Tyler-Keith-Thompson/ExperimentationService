// Tests of what a service's snapshot announces, without the SDK: each reads its answers from a
// closure and collects the announcements, so it can be copied into another file and still run.

#if canImport(ConfigCat)
@testable import ConfigCatExample
import FeatureFlags
import Synchronization
import Testing

@Suite("ValueSnapshot")
struct ValueSnapshotTests {
    @Test("A load that starts the vendor answering announces every key followed while it threw")
    func startingAnswersAnnouncesAll() {
        let announced = Mutex<[[String]]>([])
        let sut = ValueSnapshot { keys in announced.withLock { $0.append(keys) } }
        _ = try? sut.resolve("new_checkout", in: EvaluationContext()) { _, _ in .bool(true) }
        _ = try? sut.resolve("dark_mode", in: EvaluationContext()) { _, _ in .bool(true) }
        let expected = [["dark_mode", "new_checkout"]]

        sut.record(.ready, announcingAll: false)

        let actual = announced.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A load that stops the vendor answering announces every followed key")
    func stoppingAnswersAnnouncesAll() throws {
        let announced = Mutex<[[String]]>([])
        let sut = ValueSnapshot { keys in announced.withLock { $0.append(keys) } }
        sut.record(.stale(.rateLimited), announcingAll: false)
        _ = try sut.resolve("new_checkout", in: EvaluationContext()) { _, _ in .bool(true) }
        _ = try sut.resolve("dark_mode", in: EvaluationContext()) { _, _ in nil }
        let expected = [["dark_mode", "new_checkout"]]

        sut.record(.failed(.serverError), announcingAll: false)

        let actual = announced.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A switch announces every followed key, once each, though the vendor answered before and after")
    func switchAnnouncesAll() throws {
        let announced = Mutex<[[String]]>([])
        let sut = ValueSnapshot { keys in announced.withLock { $0.append(keys) } }
        sut.record(.ready, announcingAll: true)
        _ = try sut.resolve("new_checkout", in: EvaluationContext()) { _, _ in .bool(true) }
        _ = try sut.resolve("new_checkout", in: EvaluationContext(targetingKey: "user-2")) { _, _ in .bool(true) }
        let expected = [["new_checkout"]]

        sut.record(.ready, announcingAll: true)

        let actual = announced.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A refresh that leaves the vendor answering announces nothing")
    func refreshAnnouncesNothing() throws {
        let announced = Mutex<[[String]]>([])
        let sut = ValueSnapshot { keys in announced.withLock { $0.append(keys) } }
        sut.record(.ready, announcingAll: false)
        _ = try sut.resolve("new_checkout", in: EvaluationContext()) { _, _ in .bool(true) }
        let expected: [[String]] = []

        sut.record(.stale(.serverError), announcingAll: false)

        let actual = announced.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("Resolving before a load throws VendorError.notReady and follows the key, so an update that gives it a value announces it")
    func unloadedResolveFollows() {
        let announced = Mutex<[[String]]>([])
        let sut = ValueSnapshot { keys in announced.withLock { $0.append(keys) } }
        let expectedError = VendorError.notReady
        let expected = [["new_checkout"]]

        #expect(throws: expectedError) {
            try sut.resolve("new_checkout", in: EvaluationContext()) { _, _ in .bool(true) }
        }
        sut.update { _, _ in .bool(true) }

        let actual = announced.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("Resolving after a failed load with nothing to answer from throws VendorError.failed")
    func failedResolveThrowsFailed() {
        let sut = ValueSnapshot { _ in }
        sut.record(.failed(.unreachable), announcingAll: false)
        let expectedError = VendorError.failed

        #expect(throws: expectedError) {
            try sut.resolve("new_checkout", in: EvaluationContext()) { _, _ in .bool(true) }
        }
    }

    @Test("Resolving keeps the answer a followed key was announced with, so the next update diffs against it")
    func resolveKeepsAnnouncedAnswer() throws {
        let announced = Mutex<[[String]]>([])
        let sut = ValueSnapshot { keys in announced.withLock { $0.append(keys) } }
        sut.record(.ready, announcingAll: false)
        _ = try sut.resolve("new_checkout", in: EvaluationContext()) { _, _ in .bool(true) }
        let expectedValue: FlagValue? = .bool(false)
        let expected = [["new_checkout"]]

        let value = try sut.resolve("new_checkout", in: EvaluationContext()) { _, _ in .bool(false) }
        sut.update { _, _ in .bool(false) }

        let actual = announced.withLock { $0 }
        #expect(value == expectedValue)
        #expect(actual == expected)
    }

    @Test("An update announces a key once when its answer changed in any context it was resolved in, and not when none changed")
    func updateDiffsEveryContext() throws {
        let announced = Mutex<[[String]]>([])
        let sut = ValueSnapshot { keys in announced.withLock { $0.append(keys) } }
        sut.record(.ready, announcingAll: false)
        let first = EvaluationContext(targetingKey: "user-1")
        let second = EvaluationContext(targetingKey: "user-2")
        _ = try sut.resolve("new_checkout", in: first) { _, _ in .bool(false) }
        _ = try sut.resolve("new_checkout", in: second) { _, _ in .bool(false) }
        _ = try sut.resolve("dark_mode", in: first) { _, _ in .bool(true) }
        // Only user-2's new_checkout changes.
        func answer(_ key: String, _ context: EvaluationContext) -> FlagValue? {
            switch (key, context) {
            case ("dark_mode", _): .bool(true)
            case ("new_checkout", second): .bool(true)
            default: .bool(false)
            }
        }
        let expected = [["new_checkout"]]

        sut.update(reading: answer)

        let actual = announced.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("An empty context reads as the latest start's context, and a non-empty one as itself")
    func emptyContextStandsForStart() throws {
        let sut = ValueSnapshot { _ in }
        sut.record(.ready, announcingAll: false)
        let started = EvaluationContext(targetingKey: "user-1")
        let named = EvaluationContext(targetingKey: "user-2")
        let read = Mutex<[EvaluationContext]>([])
        let expected = [started, named]

        sut.start(for: started)
        _ = try sut.resolve("new_checkout", in: EvaluationContext()) { _, context in
            read.withLock { $0.append(context) }
            return nil
        }
        _ = try sut.resolve("new_checkout", in: named) { _, context in
            read.withLock { $0.append(context) }
            return nil
        }

        let actual = read.withLock { $0 }
        #expect(actual == expected)
    }
}
#endif
