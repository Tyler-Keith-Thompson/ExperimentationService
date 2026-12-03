// Each test is self-contained: it builds its own bases and states its own expectations, so it can
// be copied into another file and still run.
//
// No test sleeps. A base is an AsyncStream the test feeds, which buffers what it is given until
// the merge reads it, and the test asks for each element before feeding the next, so the order
// the merge sees is the order the test fed. A base's reading is seen to stop through its stream's
// onTermination, which sends a SingleValueSubject the test awaits.

import Afluent
import ExperimentationServiceTestSupport
@testable import FeatureFlags
import PropertyBased
import Testing

@Suite("Merge", .timeLimit(.minutes(1)))
struct MergeTests {
    @Test("A merge of no bases ends at once")
    func emptyEnds() async throws {
        let sut = Merge<Int>([])
        let expected: [Int] = []

        var actual: [Int] = []
        for try await element in sut {
            actual.append(element)
        }

        #expect(actual == expected)
    }

    @Test("A merge of one base gives that base's elements in order, then ends")
    func oneBase() async throws {
        let (base, baseContinuation) = AsyncStream.makeStream(of: Int.self)
        baseContinuation.yield(1)
        baseContinuation.yield(2)
        baseContinuation.yield(3)
        baseContinuation.finish()
        let sut = Merge([base.eraseToAnyAsyncSequence()])
        let expected = [1, 2, 3]

        var actual: [Int] = []
        for try await element in sut {
            actual.append(element)
        }

        #expect(actual == expected)
    }

    @Test("A merge gives each element as its base produces it, keeping each base's order")
    func interleavesInArrivalOrder() async throws {
        let (first, firstContinuation) = AsyncStream.makeStream(of: Int.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: Int.self)
        let sut = Merge([first.eraseToAnyAsyncSequence(), second.eraseToAnyAsyncSequence()])
        let expected: [Int?] = [1, 10, 2, 20, 3, nil]

        var iterator = sut.makeAsyncIterator()
        var actual: [Int?] = []
        firstContinuation.yield(1)
        actual.append(try await iterator.next())
        secondContinuation.yield(10)
        actual.append(try await iterator.next())
        firstContinuation.yield(2)
        actual.append(try await iterator.next())
        secondContinuation.yield(20)
        secondContinuation.finish()
        actual.append(try await iterator.next())
        firstContinuation.yield(3)
        firstContinuation.finish()
        actual.append(try await iterator.next())
        actual.append(try await iterator.next())

        #expect(actual == expected)
    }

    @Test("Breaking out of the iteration stops the reading of every base")
    func breakingOutStopsReading() async throws {
        let (base, baseContinuation) = AsyncStream.makeStream(of: Int.self)
        let readingEndedByCancellation = SingleValueSubject<Bool>()
        baseContinuation.onTermination = { termination in
            if case .cancelled = termination {
                try? readingEndedByCancellation.send(true)
            } else {
                try? readingEndedByCancellation.send(false)
            }
        }
        let sut = Merge([base.eraseToAnyAsyncSequence()])
        baseContinuation.yield(1)
        let expected = true

        for try await _ in sut {
            break
        }
        let actual = try await readingEndedByCancellation.execute()

        #expect(actual == expected)
    }

    @Test("A base's error ends the merge with that error and stops the reading of the open bases")
    func errorStopsOpenBases() async throws {
        struct BaseFailed: Error, Equatable {}
        let (open, openContinuation) = AsyncStream.makeStream(of: Int.self)
        let openReadingEndedByCancellation = SingleValueSubject<Bool>()
        openContinuation.onTermination = { termination in
            if case .cancelled = termination {
                try? openReadingEndedByCancellation.send(true)
            } else {
                try? openReadingEndedByCancellation.send(false)
            }
        }
        let (failing, failingContinuation) = AsyncThrowingStream.makeStream(of: Int.self)
        let sut = Merge([open.eraseToAnyAsyncSequence(), failing.eraseToAnyAsyncSequence()])
        let expectedError = BaseFailed()
        let expectedCancelled = true

        var iterator = sut.makeAsyncIterator()
        openContinuation.yield(1)
        _ = try await iterator.next()
        failingContinuation.finish(throwing: BaseFailed())
        let actualError = await #expect(throws: BaseFailed.self) {
            while try await iterator.next() != nil {}
        }
        let actualCancelled = try await openReadingEndedByCancellation.execute()

        #expect(actualError == expectedError)
        #expect(actualCancelled == expectedCancelled)
    }

    @Test("A base's error ends the merge though another base ignores cancellation")
    func errorEndsDespiteBaseIgnoringCancellation() async throws {
        struct BaseFailed: Error, Equatable {}
        // Its one element waits in an unstructured task, which the merge's cancellation doesn't
        // reach, so the base ends only when the test opens the gate.
        let release = SingleValueSubject<Void>()
        let waitingStarted = SingleValueSubject<Void>()
        let ignoresCancellation = AsyncThrowingStream<Int, any Error> {
            try? waitingStarted.send()
            try await Task { try await release.execute() }.value
            return nil
        }
        let (failing, failingContinuation) = AsyncThrowingStream.makeStream(of: Int.self)
        let sut = Merge([ignoresCancellation.eraseToAnyAsyncSequence(), failing.eraseToAnyAsyncSequence()])
        let expected = BaseFailed()

        var iterator = sut.makeAsyncIterator()
        try await waitingStarted.execute()
        failingContinuation.finish(throwing: BaseFailed())
        let actual = await #expect(throws: BaseFailed.self) {
            while try await iterator.next() != nil {}
        }
        try? release.send()

        #expect(actual == expected)
    }

    @Test("A merge of finite bases gives every element once, each base's in its order", .tags(.randomized))
    func matchesEachBaseInOrder() async {
        let bases = Gen.int(in: 0 ... 99).array(of: 0 ... 5).array(of: 0 ... 4)
        await propertyCheck(count: 200, input: bases) { bases in
            // Each element carries its base's index in its hundreds, so the output splits back
            // into the bases.
            let tagged = bases.enumerated().map { index, base in base.map { index * 100 + $0 } }
            let sut = Merge(tagged.map { elements in
                AsyncStream(Int.self) { continuation in
                    for element in elements {
                        continuation.yield(element)
                    }
                    continuation.finish()
                }
                .eraseToAnyAsyncSequence()
            })
            let expected = tagged

            var merged: [Int] = []
            for try await element in sut {
                merged.append(element)
            }
            let actual = tagged.indices.map { index in merged.filter { $0 / 100 == index } }

            #expect(actual == expected)
        }
    }
}
