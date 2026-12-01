// Tests of what a service's snapshot announces, without the SDK: each reads its answers from a
// closure and collects the announcements, so it can be copied into another file and still run.

#if canImport(Statsig)
import FeatureFlags
@testable import StatsigExample
import Synchronization
import Testing

@Suite("ValueSnapshot")
struct ValueSnapshotTests {
    @Test("A load that starts the vendor answering announces every key followed while it threw")
    func startingAnswersAnnouncesAll() {
        let announced = Mutex<[[String]]>([])
        let sut = ValueSnapshot { keys in announced.withLock { $0.append(keys) } }
        _ = try? sut.resolve("new_checkout") { _ in .bool(true) }
        _ = try? sut.resolve("dark_mode") { _ in .bool(true) }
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
        _ = try sut.resolve("new_checkout") { _ in .bool(true) }
        _ = try sut.resolve("dark_mode") { _ in nil }
        let expected = [["dark_mode", "new_checkout"]]

        sut.record(.failed(.serverError), announcingAll: false)

        let actual = announced.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A switch announces every followed key though the vendor answered before and after")
    func switchAnnouncesAll() throws {
        let announced = Mutex<[[String]]>([])
        let sut = ValueSnapshot { keys in announced.withLock { $0.append(keys) } }
        sut.record(.ready, announcingAll: true)
        _ = try sut.resolve("new_checkout") { _ in .bool(true) }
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
        _ = try sut.resolve("new_checkout") { _ in .bool(true) }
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
            try sut.resolve("new_checkout") { _ in .bool(true) }
        }
        sut.update { _ in .bool(true) }

        let actual = announced.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("Resolving after a failed load with nothing to answer from throws VendorError.failed")
    func failedResolveThrowsFailed() {
        let sut = ValueSnapshot { _ in }
        sut.record(.failed(.unreachable), announcingAll: false)
        let expectedError = VendorError.failed

        #expect(throws: expectedError) {
            try sut.resolve("new_checkout") { _ in .bool(true) }
        }
    }

    @Test("Resolving keeps the answer a followed key was announced with, so the next update diffs against it")
    func resolveKeepsAnnouncedAnswer() throws {
        let announced = Mutex<[[String]]>([])
        let sut = ValueSnapshot { keys in announced.withLock { $0.append(keys) } }
        sut.record(.ready, announcingAll: false)
        _ = try sut.resolve("new_checkout") { _ in .bool(true) }
        let expectedValue: FlagValue? = .bool(false)
        let expected = [["new_checkout"]]

        let value = try sut.resolve("new_checkout") { _ in .bool(false) }
        sut.update { _ in .bool(false) }

        let actual = announced.withLock { $0 }
        #expect(value == expectedValue)
        #expect(actual == expected)
    }
}
#endif
