// Each test is self-contained; see OFREPVendorTests.swift. These pin when EvaluationCaches says a
// fetch starts and which contexts it keeps, at the instants the test picks. Through the vendor, a
// refetch starts in an unstructured Task, so when it lands shows only through what it reports.

import Clocks
import FeatureFlags
@testable import OFREPVendorModule
import Testing

@Suite("EvaluationCaches")
struct EvaluationCachesTests {
    @Test("A context whose fetch hasn't ended starts no second fetch")
    func noSecondFetchWhileFetching() throws {
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let context = EvaluationContext(targetingKey: "user-2")
        let now = AnyClock(TestClock()).now
        var sut = EvaluationCaches(limits: limits)
        let expectedFirst = true
        let expectedSecond = false

        let actualFirst = sut.use(context, at: now).started != nil
        let actualSecond = sut.use(context, at: now).started != nil

        #expect(actualFirst == expectedFirst)
        #expect(actualSecond == expectedSecond)
    }

    @Test("A context the server asked to wait for starts no fetch until the wait has passed, though maxAge has")
    func retryAfterHoldsFetch() throws {
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let context = EvaluationContext(targetingKey: "user-2")
        let start = AnyClock(TestClock()).now
        var sut = EvaluationCaches(limits: limits)
        let started = sut.use(context, at: start).started
        let fetch = try #require(started)
        let recorded = sut.finish(fetch, with: .failed(.rateLimited, retryAfter: .seconds(120)))
        let expectedHeld = false
        let expectedDue = true

        let actualHeld = sut.use(context, at: start.advanced(by: .seconds(119))).started != nil
        let actualDue = sut.use(context, at: start.advanced(by: .seconds(120))).started != nil

        #expect(recorded == .failure(.rateLimited))
        #expect(actualHeld == expectedHeld)
        #expect(actualDue == expectedDue)
    }

    @Test("A Retry-After for one context holds back a new context's first fetch, which still hasn't fetched")
    func retryAfterHoldsOtherContexts() throws {
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let limited = EvaluationContext(targetingKey: "user-2")
        let other = EvaluationContext(targetingKey: "user-3")
        let start = AnyClock(TestClock()).now
        var sut = EvaluationCaches(limits: limits)
        let started = sut.use(limited, at: start).started
        let fetch = try #require(started)
        _ = sut.finish(fetch, with: .failed(.serverError, retryAfter: .seconds(120)))
        let expectedHeldFailure: OFREPVendor.Failure? = .serverError

        let held = sut.use(other, at: start.advanced(by: .seconds(119)))
        let actualHeldFailure = sut.failureHolding(at: start.advanced(by: .seconds(119)))
        let actualPassedFailure = sut.failureHolding(at: start.advanced(by: .seconds(120)))
        let due = sut.use(other, at: start.advanced(by: .seconds(120)))

        #expect(held.started == nil)
        #expect(held.hasFetched == false)
        #expect(actualHeldFailure == expectedHeldFailure)
        #expect(actualPassedFailure == nil)
        #expect(due.started != nil)
    }

    @Test("A shorter Retry-After that lands later doesn't shorten the wait one before it asked for")
    func longerHoldKept() throws {
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let first = EvaluationContext(targetingKey: "user-2")
        let second = EvaluationContext(targetingKey: "user-3")
        let third = EvaluationContext(targetingKey: "user-4")
        let start = AnyClock(TestClock()).now
        var sut = EvaluationCaches(limits: limits)
        let firstStarted = sut.use(first, at: start).started
        let secondStarted = sut.use(second, at: start).started
        let firstFetch = try #require(firstStarted)
        let secondFetch = try #require(secondStarted)
        _ = sut.finish(firstFetch, with: .failed(.rateLimited, retryAfter: .seconds(120)))
        _ = sut.finish(secondFetch, with: .failed(.rateLimited, retryAfter: .seconds(10)))
        let expected = false

        let actual = sut.use(third, at: start.advanced(by: .seconds(60))).started != nil

        #expect(actual == expected)
    }

    @Test("A failure without a Retry-After holds nothing back")
    func failureWithoutRetryAfterHoldsNothing() throws {
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let failing = EvaluationContext(targetingKey: "user-2")
        let other = EvaluationContext(targetingKey: "user-3")
        let start = AnyClock(TestClock()).now
        var sut = EvaluationCaches(limits: limits)
        let started = sut.use(failing, at: start).started
        let fetch = try #require(started)
        _ = sut.finish(fetch, with: .failed(.serverError, retryAfter: nil))
        let expected = true

        let actual = sut.use(other, at: start).started != nil

        #expect(actual == expected)
        #expect(sut.failureHolding(at: start) == nil)
    }

    @Test("A context whose fetch is in flight isn't dropped past the count limit, and keeps the values it lands")
    func inFlightNotDropped() throws {
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 1, maxAge: .seconds(30))
        let fetching = EvaluationContext(targetingKey: "user-2")
        let other = EvaluationContext(targetingKey: "user-3")
        let now = AnyClock(TestClock()).now
        var sut = EvaluationCaches(limits: limits)
        let started = sut.use(fetching, at: now).started
        let fetch = try #require(started)
        let expected: Result<FlagValue?, VendorError> = .success(.int(2))

        _ = sut.use(other, at: now)
        _ = sut.finish(fetch, with: .evaluated(["limit": .value(.int(2))], eTag: nil))
        let actual = sut.lookUp("limit", for: fetching, at: now).answer

        #expect(actual == expected)
    }

    @Test("Past the count limit, the least recently used idle context is dropped, not the one just used")
    func leastRecentlyUsedIdleDropped() throws {
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 2, maxAge: .seconds(30))
        let first = EvaluationContext(targetingKey: "user-2")
        let second = EvaluationContext(targetingKey: "user-3")
        let third = EvaluationContext(targetingKey: "user-4")
        let now = AnyClock(TestClock()).now
        var sut = EvaluationCaches(limits: limits)
        for context in [first, second] {
            let started = sut.use(context, at: now).started
            let fetch = try #require(started)
            _ = sut.finish(fetch, with: .evaluated(["limit": .value(.int(1))], eTag: nil))
        }
        _ = sut.use(first, at: now)
        let expectedKept: Result<FlagValue?, VendorError> = .success(.int(1))
        let expectedDropped: Result<FlagValue?, VendorError> = .failure(.notReady)

        _ = sut.use(third, at: now)
        let kept = sut.lookUp("limit", for: first, at: now).answer
        let dropped = sut.lookUp("limit", for: second, at: now).answer

        #expect(kept == expectedKept)
        #expect(dropped == expectedDropped)
    }

    @Test("A context starts a fetch once maxAge has passed since its last request was sent, and not a moment before, failed or not",
          arguments: [Outcome.evaluated([:], eTag: nil), .failed(.serverError, retryAfter: nil)])
    func maxAgeBoundary(outcome: Outcome) throws {
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10, maxAge: .seconds(30))
        let context = EvaluationContext(targetingKey: "user-2")
        let start = AnyClock(TestClock()).now
        var sut = EvaluationCaches(limits: limits)
        let started = sut.use(context, at: start).started
        let fetch = try #require(started)
        _ = sut.finish(fetch, with: outcome)
        let expectedEarly = false
        let expectedDue = true

        let early = sut.use(context, at: start.advanced(by: .seconds(30) - .nanoseconds(1)))
        let actualDue = sut.use(context, at: start.advanced(by: .seconds(30))).started != nil

        #expect((early.started != nil) == expectedEarly)
        #expect(early.hasFetched)
        #expect(actualDue == expectedDue)
    }

    @Test("The vendor's own evaluations start a fetch once maxAge has passed since their last request was sent, unless a Retry-After holds it")
    func ownMaxAgeAndHold() throws {
        let start = AnyClock(TestClock()).now
        var sut = EvaluationCache(context: EvaluationContext())
        let started = sut.use(at: start, maxAge: .seconds(30), notBefore: nil).started
        let fetch = try #require(started)
        _ = try sut.record(.evaluated([:], eTag: nil), of: fetch.attempt)
        sut.endFetch()
        let due = start.advanced(by: .seconds(30))

        let early = sut.use(at: due.advanced(by: .nanoseconds(-1)), maxAge: .seconds(30), notBefore: nil).started
        let held = sut.use(at: due, maxAge: .seconds(30), notBefore: due.advanced(by: .nanoseconds(1))).started
        let passed = sut.use(at: due, maxAge: .seconds(30), notBefore: due).started

        #expect(early == nil)
        #expect(held == nil)
        #expect(passed != nil)
    }

    @Test("A context used while every other kept is fetching stays, past the count limit, rather than being dropped at once")
    func usedContextKept() throws {
        let limits = try OFREPVendor.ContextCacheLimits(countLimit: 1, maxAge: .seconds(30))
        let fetching = EvaluationContext(targetingKey: "user-2")
        let limited = EvaluationContext(targetingKey: "user-3")
        let held = EvaluationContext(targetingKey: "user-4")
        let now = AnyClock(TestClock()).now
        var sut = EvaluationCaches(limits: limits)
        _ = sut.use(fetching, at: now)
        let started = sut.use(limited, at: now).started
        let fetch = try #require(started)
        _ = sut.finish(fetch, with: .failed(.rateLimited, retryAfter: .seconds(120)))
        let expected: Result<FlagValue?, VendorError> = .failure(.notReady)

        let actual = sut.lookUp("limit", for: held, at: now).answer

        #expect(actual == expected)
    }
}
