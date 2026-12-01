// Tests of the SDK path: each opts into the real service with
// `Container.splitService.useProduction()`, so real Split SDK clients sync through the vendor's
// reverse proxy and evaluate on the device, and answers their requests with MockSplitTransport,
// the seam the proxy sends every request through.
//
// Fixtures/splitChanges.json and splitChanges-update.json are `/splitChanges` responses in the
// shape Split's SDK endpoint gives for flags spec 1.3 (the SDK sends `s=1.3`), as ios-client
// 3.8.2's own `SplitTests/Resources/simple_split_change.json` records it: definitions under `ff`,
// rule-based segments under `rbs`, each with its since (`s`) and till (`t`) change numbers. The
// SDK asks again with `since` set to the till it got until the two are equal, so the mocks answer a
// `since` they have nothing newer for with an empty change. Fixtures/memberships.json is a
// `/memberships/{key}` response for a key in no segment.
//
// Each test is self-contained: it builds its own mocks, so it can be copied into another file and
// still run. The SDK keeps its cache in a file in the user's caches directory named for the cache
// prefix and SDK key, so each test uses a prefix of its own. The SDK still flushes to that file
// from its own queues after a client is destroyed, with nothing that says when it's done, and Core
// Data logs I/O errors, or makes the file again, when it's removed under it. So no test removes
// its files; SDKCacheCleanup removes every file this suite's prefixes name once the whole suite has
// run, and before, for a run that ended early. The suite is
// serialized as the other SDK suites are, so the SDK's clients don't overlap. Each test ends once
// its vendor's changes have ended, which the service sends after the SDK has destroyed its client.
//
// No test sleeps: a load ends once the SDK says it's ready, after its requests. Refreshes and
// timeouts run on a TestClock the test advances, past a deadline set before the event the test
// waits for, so they fire whether or not the vendor is asleep yet.

#if canImport(Split)
import Afluent
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
import Mockable
@testable import SplitExample
import Synchronization
import Testing

@Suite("SplitVendor through the SDK", .serialized, .timeLimit(.minutes(1)), SDKCacheCleanup())
struct SplitVendorSDKTests {
    @Test("A whitelisted key gets its whitelist's treatment, and a bucketed key the treatment its bucket falls in")
    func individualTargetAndBucketing() async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            let body = if path.hasSuffix("/splitChanges") {
                since == "-1" ? definitions : Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8)
            } else if path.contains("/memberships/") {
                memberships
            } else {
                Data()
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask { SplitHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        // new_checkout gives "on" to the whitelisted vip-user, and to the buckets 1 to 50 of its
        // rollout; tWZaM9KzZ falls in bucket 50 and fXvNwWFb7SXp in bucket 51 for its seed, as
        // ios-client 3.8.2's SplitTests/Resources/murmur3-sample-data-v2.csv gives them. The
        // whitelist matches the matching key, whatever bucket the bucketing key falls in.
        let targeted = EvaluationContext(targetingKey: "vip-user", attributes: ["bucketingKey": .string("fXvNwWFb7SXp")])
        let lastIn = EvaluationContext(targetingKey: "user-1", attributes: ["bucketingKey": .string("tWZaM9KzZ")])
        let firstOut = EvaluationContext(targetingKey: "user-1", attributes: ["bucketingKey": .string("fXvNwWFb7SXp")])
        let expected: [FlagEvaluation<String>] = [
            FlagEvaluation(value: "on", reason: .resolved(by: "split")),
            FlagEvaluation(value: "on", reason: .resolved(by: "split")),
            FlagEvaluation(value: "off", reason: .resolved(by: "split"))
        ]
        let expectedStatus = SplitVendor.Status.ready

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let vendor = SplitVendor(configuration: configuration, name: "split")
            let sut = FlagClient(vendor: vendor)
            let flag = FeatureFlag("new_checkout", default: "none")

            var evaluations: [FlagEvaluation<String>] = []
            for context in [targeted, lastIn, firstOut] {
                try await vendor.start(for: context).execute()
                evaluations.append(sut.evaluation(of: flag))
            }
            return (evaluations: evaluations, status: vendor.status, changes: vendor.changes)
        }
        // The vendor is gone: its changes end once the SDK has destroyed its client.
        for try await _ in actual.changes {}

        #expect(actual.evaluations == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test("Each bucketing key gets the treatment of the bucket Split's published MurmurHash3 vectors give it")
    func bucketsMatchPublishedVectors() async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        // Rows of ios-client 3.8.2's SplitTests/Resources/murmur3-sample-data-v2.csv, as they are:
        // the seed, the key, its MurmurHash3 and its bucket (1 to 100). Its first ten rows, and rows
        // whose buckets are the boundaries 1, 50, 51 and 100.
        let vectorsURL = try #require(Bundle.module.url(forResource: "murmur3-sample-data-v2", withExtension: "csv", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: vectorsURL, encoding: .utf8)
            .split(separator: "\n")
            .map { $0.split(separator: ",").map(String.init) }
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            let body = if path.hasSuffix("/splitChanges") {
                since == "-1" ? definitions : Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8)
            } else if path.contains("/memberships/") {
                memberships
            } else {
                Data()
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask { SplitHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        // bucket_probe has the vectors' seed, and one partition of one percent per bucket, each
        // named for its bucket, so its treatment is the bucket.
        let expectedSeeds: Set<String> = ["467569525"]
        var expected: [String: FlagValue?] = [:]
        for row in rows {
            expected.updateValue(.string("b\(row[3])"), forKey: row[1])
        }
        let expectedCount = 14

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let sut = SplitVendor(configuration: configuration)

            var values: [String: FlagValue?] = [:]
            for row in rows {
                try await sut.start(for: EvaluationContext(targetingKey: "user-1", attributes: ["bucketingKey": .string(row[1])])).execute()
                values.updateValue(try sut.resolve("bucket_probe", in: EvaluationContext()), forKey: row[1])
            }
            return (values: values, changes: sut.changes)
        }
        for try await _ in actual.changes {}

        #expect(Set(rows.map { $0[0] }) == expectedSeeds)
        #expect(actual.values.count == expectedCount)
        #expect(actual.values == expected)
    }

    @Test("A killed feature flag gives its default treatment, though its rules would give another")
    func killedFlagGivesDefault() async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            let body = if path.hasSuffix("/splitChanges") {
                since == "-1" ? definitions : Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8)
            } else if path.contains("/memberships/") {
                memberships
            } else {
                Data()
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask { SplitHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        // killed_feature's one rule gives every key "on"; it is killed, with "off" its default.
        let expected = FlagEvaluation(value: "off", reason: .resolved(by: "SplitVendor"))

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let vendor = SplitVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (evaluation: sut.evaluation(of: FeatureFlag("killed_feature", default: "none")), changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
    }

    @Test("A refresh that downloads a changed definition emits its key, and the flag gets its new treatment")
    func refreshAppliesUpdate() async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let updateURL = try #require(Bundle.module.url(forResource: "splitChanges-update", withExtension: "json", subdirectory: "Fixtures"))
        let update = try Data(contentsOf: updateURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", refreshInterval: .seconds(60), cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        // Split has the update to give once the test publishes it: new_checkout rolled out to
        // every bucket, from the change number the first definitions end at.
        let published = Mutex(false)
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            let body = if path.hasSuffix("/splitChanges") {
                if since == "-1" {
                    definitions
                } else if since == "1732000000000", published.withLock({ $0 }) {
                    update
                } else {
                    Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8)
                }
            } else if path.contains("/memberships/") {
                memberships
            } else {
                Data()
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask { SplitHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let clock = TestClock()
        let flag = FeatureFlag("new_checkout", default: "none")
        // fXvNwWFb7SXp falls in bucket 51, outside the first rollout's 50 and inside the update's.
        let context = EvaluationContext(targetingKey: "user-1", attributes: ["bucketingKey": .string("fXvNwWFb7SXp")])
        // The start sends the key twice: as a key it changed, then as every key after a start.
        let expectedFirst: [String?] = ["new_checkout", "new_checkout"]
        let expectedRefreshed: [String] = ["new_checkout"]
        let expectedBefore = FlagEvaluation(value: "off", reason: .resolved(by: "SplitVendor"))
        let expectedAfter = FlagEvaluation(value: "on", reason: .resolved(by: "SplitVendor"))

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(clock) }
            let vendor = SplitVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            // Resolving the key before the load is how the vendor learns to follow it.
            _ = sut.evaluation(of: flag)
            var changes = vendor.changes.makeAsyncIterator()
            try await vendor.start(for: context).execute()
            let first = [try await changes.next(), try await changes.next()]
            let before = sut.evaluation(of: flag)
            published.withLock { $0 = true }
            let refreshing = Task { await vendor.run() }

            await clock.advance(by: .seconds(61))
            let refreshed = try await changes.next()
            refreshing.cancel()
            await refreshing.value
            return (
                first: first,
                before: before,
                refreshed: refreshed,
                after: sut.evaluation(of: flag),
                changes: changes
            )
        }
        // Whatever else the refresh sent arrives before the end the released vendor sends.
        var refreshed = actual.refreshed.map { [$0] } ?? []
        var changes = actual.changes
        while let key = try await changes.next() {
            refreshed.append(key)
        }

        #expect(actual.first == expectedFirst)
        #expect(actual.before == expectedBefore)
        #expect(refreshed == expectedRefreshed)
        #expect(actual.after == expectedAfter)
    }

    @Test("A refresh lets the client it replaces flush the impressions it made while the refresh loaded to Split through the transport")
    func replacedClientFlushesImpressions() async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", refreshInterval: .seconds(60), cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        // An SDK client sends the impressions in the cache it shares as it starts, so the
        // refresh's client sends the first request. An impression the replaced client makes after
        // that only its own flush sends, as the refresh destroys it.
        let impressions = Mutex<[[String]]>([])
        let refreshStarted = SingleValueSubject<Void>()
        let flushed = SingleValueSubject<[String]>()
        // Definitions answer at once until the test holds them, then once it releases them.
        let holding = Mutex(false)
        let released = SingleValueSubject<Void>()
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            if path.hasSuffix("/testImpressions/bulk") {
                let reported = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [[String: Any]] ?? []
                let address = "\(request.url?.scheme ?? "")://\(request.url?.host ?? "")\(path)"
                let sent = impressions.withLock { sent in
                    sent.append([address] + reported.compactMap { $0["f"] as? String })
                    return sent
                }
                if sent.count == 1 {
                    try? refreshStarted.send()
                } else if sent.count == 2 {
                    try? flushed.send(sent[1])
                }
            }
            let held = path.hasSuffix("/splitChanges") && holding.withLock { $0 }
            let body = if path.hasSuffix("/splitChanges") {
                since == "-1" ? definitions : Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8)
            } else if path.contains("/memberships/") {
                memberships
            } else {
                Data()
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask {
                if held {
                    try await released.execute()
                }
                return SplitHTTPResponse(response: response, body: body)
            }
            .eraseToAnyUnitOfWork()
        }
        let clock = TestClock()
        let expectedAddress = "https://events.split.io/api/testImpressions/bulk"
        let expectedFlag = "killed_feature"

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(clock) }
            let vendor = SplitVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            _ = sut.evaluation(of: FeatureFlag("new_checkout", default: "none"))
            holding.withLock { $0 = true }
            let refreshing = Task { await vendor.run() }
            await clock.advance(by: .seconds(61))
            try await refreshStarted.execute()
            // The refresh's client waits for its definitions, so the client it replaces answers.
            _ = sut.evaluation(of: FeatureFlag("killed_feature", default: "none"))

            try released.send()
            let reported = try await flushed.execute()
            refreshing.cancel()
            await refreshing.value
            return (reported: reported, changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.reported.first == expectedAddress)
        #expect(actual.reported.contains(expectedFlag))
    }

    @Test("A flag's .config key answers with the configuration its treatment carries, and nil for a treatment without one")
    func treatmentConfiguration() async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            let body = if path.hasSuffix("/splitChanges") {
                since == "-1" ? definitions : Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8)
            } else if path.contains("/memberships/") {
                memberships
            } else {
                Data()
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask { SplitHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        // new_checkout's "on" carries {"color":"green","steps":2}; its "off" carries nothing.
        let expectedOn: FlagValue? = .structure(["color": .string("green"), "steps": .int(2)])
        let expectedOff: FlagValue? = nil

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let sut = SplitVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext(targetingKey: "vip-user")).execute()
            let on = try sut.resolve("new_checkout.config", in: EvaluationContext())
            try await sut.start(for: EvaluationContext(targetingKey: "user-1", attributes: ["bucketingKey": .string("fXvNwWFb7SXp")])).execute()
            let off = try sut.resolve("new_checkout.config", in: EvaluationContext())
            return (on: on, off: off, changes: sut.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.on == expectedOn)
        #expect(actual.off == expectedOff)
    }

    @Test("A feature flag the SDK doesn't hold gets its control treatment, which resolves to nil, so a client asks its next vendor")
    func unknownFlagFallsThrough() async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            let body = if path.hasSuffix("/splitChanges") {
                since == "-1" ? definitions : Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8)
            } else if path.contains("/memberships/") {
                memberships
            } else {
                Data()
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask { SplitHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedAbsent: FlagValue? = nil
        let expectedNext = FlagEvaluation(value: "on", reason: .resolved(by: "bundled"))
        let expectedDefault = FlagEvaluation(value: "off", reason: .default)

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let vendor = SplitVendor(configuration: configuration)
            let sut = FlagClient(vendors: [vendor, StaticVendor(["retired_flag": .string("on")], name: "bundled")])

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (
                absent: try vendor.resolve("unknown_flag", in: EvaluationContext()),
                next: sut.evaluation(of: FeatureFlag("retired_flag", default: "off")),
                fallback: sut.evaluation(of: FeatureFlag("unknown_flag", default: "off")),
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.absent == expectedAbsent)
        #expect(actual.next == expectedNext)
        #expect(actual.fallback == expectedDefault)
    }

    @Test("A malformed response after a good load fails the start with malformedResponse, and the vendor stays stale, answering with its values")
    func malformedResponseKeepsValues() async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        let malformed = Data("<html>Service Unavailable</html>".utf8)
        // Split answers well until the test says otherwise.
        let failing = Mutex(false)
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            let body = if path.hasSuffix("/splitChanges") {
                if failing.withLock({ $0 }) {
                    malformed
                } else {
                    since == "-1" ? definitions : Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8)
                }
            } else if path.contains("/memberships/") {
                memberships
            } else {
                Data()
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask { SplitHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let context = EvaluationContext(targetingKey: "vip-user")
        let expectedFailure = SplitVendor.Failure.malformedResponse
        let expectedStatus = SplitVendor.Status.stale(.malformedResponse)
        let expected = FlagEvaluation(value: "on", reason: .resolved(by: "SplitVendor"))

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let vendor = SplitVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: context).execute()
            failing.withLock { $0 = true }

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: context).execute()
            }
            return (
                evaluation: sut.evaluation(of: FeatureFlag("new_checkout", default: "none")),
                status: vendor.status,
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test(
        "A definitions response the SDK can't use fails the first start with its reason, and flags get their defaults for a vendor failure",
        arguments: [
            (500, #"{"error": "internal"}"#, SplitVendor.Failure.serverError),
            (503, "Service Unavailable", .serverError),
            (200, "<html>Service Unavailable</html>", .malformedResponse),
            (200, "[]", .malformedResponse),
            (401, "Unauthorized", .unauthorized),
            (403, "Forbidden", .unauthorized),
            (429, "Too Many Requests", .rateLimited),
            (400, "Bad Request", .unexpectedStatus)
        ]
    )
    func failedResponse(statusCode: Int, body: String, expectedFailure: SplitVendor.Failure) async throws {
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        let failure = Data(body.utf8)
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let (status, data) = if path.hasSuffix("/splitChanges") {
                (statusCode, failure)
            } else if path.contains("/memberships/") {
                (200, memberships)
            } else {
                (200, Data())
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: status, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask { SplitHTTPResponse(response: response, body: data) }.eraseToAnyUnitOfWork()
        }
        let expectedStatus = SplitVendor.Status.failed(expectedFailure)
        let expected = FlagEvaluation(value: "none", reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let vendor = SplitVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (
                evaluation: sut.evaluation(of: FeatureFlag("new_checkout", default: "none")),
                status: vendor.status,
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test(
        "A definitions request that gets no response fails the start with unreachable, or timedOut when it timed out",
        arguments: [
            (URLError.Code.notConnectedToInternet, SplitVendor.Failure.unreachable),
            (.cannotConnectToHost, .unreachable),
            (.timedOut, .timedOut)
        ]
    )
    func transportFailure(code: URLError.Code, expectedFailure: SplitVendor.Failure) async throws {
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { throw URLError(code) }.eraseToAnyUnitOfWork()
        }
        let expectedStatus = SplitVendor.Status.failed(expectedFailure)
        let expected = FlagEvaluation(value: "none", reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let vendor = SplitVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (
                evaluation: sut.evaluation(of: FeatureFlag("new_checkout", default: "none")),
                status: vendor.status,
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test(
        "A request whose transport throws a cancellation of its own fails the start at once, as unreachable",
        arguments: [CancellationError() as any Error & Sendable, URLError(.cancelled)]
    )
    func transportCancellation(error: any Error & Sendable) async throws {
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { throw error }.eraseToAnyUnitOfWork()
        }
        // The clock never moves, so a request left unanswered would fail the test at its time
        // limit rather than time out as timedOut.
        let expectedFailure = SplitVendor.Failure.unreachable
        let expectedStatus = SplitVendor.Status.failed(.unreachable)

        let actual = await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let sut = SplitVendor(configuration: configuration)

            await #expect(throws: expectedFailure) {
                try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (status: sut.status, changes: sut.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.status == expectedStatus)
    }

    @Test("A load the SDK isn't ready for within the ready timeout fails the start with timedOut")
    func readyTimeout() async throws {
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", readyTimeout: .seconds(10), cachePrefix: cachePrefix)
        // Split never answers; the test hears when the first request has gone out, which the
        // load's deadline was set before.
        let requested = SingleValueSubject<Void>()
        let answered = SingleValueSubject<SplitHTTPResponse>()
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { _ in
            try? requested.send()
            return DeferredTask { try await answered.execute() }.eraseToAnyUnitOfWork()
        }
        let clock = TestClock()
        let expectedFailure = SplitVendor.Failure.timedOut
        let expectedStatus = SplitVendor.Status.failed(.timedOut)

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(clock) }
            let sut = SplitVendor(configuration: configuration)
            let starting = Task { try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute() }

            try await requested.execute()
            // Past the deadline: a timer that sleeps after the advance, until a deadline equal to
            // now, would wait for another.
            await clock.advance(by: .seconds(11))
            await #expect(throws: expectedFailure) {
                try await starting.value
            }
            return (status: sut.status, changes: sut.changes)
        }
        // The released vendor stops its proxy, which cancels the requests still waiting.
        for try await _ in actual.changes {}

        #expect(actual.status == expectedStatus)
    }

    @Test("A failed start for another context stops the vendor answering, rather than answer for the context before")
    func failedSwitchStopsAnswering() async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        let failing = Mutex(false)
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            let (status, body) = if path.hasSuffix("/splitChanges") {
                if failing.withLock({ $0 }) {
                    (500, Data())
                } else {
                    (200, since == "-1" ? definitions : Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8))
                }
            } else if path.contains("/memberships/") {
                (200, memberships)
            } else {
                (200, Data())
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: status, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask { SplitHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedFailure = SplitVendor.Failure.serverError
        let expectedStatus = SplitVendor.Status.failed(.serverError)
        let expected = FlagEvaluation(value: "none", reason: .error(.vendorFailure))

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let vendor = SplitVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext(targetingKey: "vip-user")).execute()
            failing.withLock { $0 = true }

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (
                evaluation: sut.evaluation(of: FeatureFlag("new_checkout", default: "none")),
                status: vendor.status,
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test(
        "A context Split can't take fails the start with invalidContext, sends nothing, and changes nothing",
        arguments: [
            EvaluationContext(),
            EvaluationContext(targetingKey: " "),
            EvaluationContext(targetingKey: "user-1", attributes: ["bucketingKey": .bool(true)])
        ]
    )
    func invalidContext(context: EvaluationContext) async throws {
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key")
        let transport = MockSplitTransport()
        let expectedFailure = SplitVendor.Failure.invalidContext
        let expectedStatus = SplitVendor.Status.notLoaded

        let actual = await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let sut = SplitVendor(configuration: configuration)

            await #expect(throws: expectedFailure) {
                try await sut.start(for: context).execute()
            }
            return (status: sut.status, changes: sut.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.status == expectedStatus)
        verify(transport).send(.any).called(.never)
    }

    @Test(
        "Starting for another context brings a consumer to the new context's treatment, and re-sends every followed key",
        arguments: [true, false]
    )
    func contextSwitchReachesConsumers(secondUserMatches: Bool) async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            let body = if path.hasSuffix("/splitChanges") {
                since == "-1" ? definitions : Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8)
            } else if path.contains("/memberships/") {
                memberships
            } else {
                Data()
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask { SplitHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        // new_checkout gives vip-user "on" by its whitelist; tWZaM9KzZ buckets into its "on" (50)
        // and fXvNwWFb7SXp into its "off" (51).
        let flag = FeatureFlag("new_checkout", default: "none")
        let firstUser = EvaluationContext(targetingKey: "vip-user")
        let secondUser = EvaluationContext(
            targetingKey: "user-2",
            attributes: ["bucketingKey": .string(secondUserMatches ? "tWZaM9KzZ" : "fXvNwWFb7SXp")]
        )
        let seen = Mutex<[String]>([])
        let listening = SingleValueSubject<Void>()
        let reached = SingleValueSubject<Void>()
        let expectedFinal = secondUserMatches ? "on" : "off"
        let expectedSeen = secondUserMatches ? ["on"] : ["on", "off"]
        // The key when its value changed, then every key, after a switch.
        let expectedAnnounced: [String?] = secondUserMatches ? ["new_checkout"] : ["new_checkout", "new_checkout"]

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let vendor = SplitVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: firstUser).execute()
            // The consumer runs in a task this closure cancels and awaits while the vendor is
            // still alive, so dropping it never races the vendor ending its changes (AFLU-90).
            let consumer = Task {
                for try await value in sut.values(of: flag) {
                    seen.withLock { $0.append(value) }
                    try? listening.send()
                    if value == expectedFinal {
                        try? reached.send()
                    }
                }
            }
            try await listening.execute()
            var changes = vendor.changes.makeAsyncIterator()

            try await vendor.start(for: secondUser).execute()
            // Every key the switch sends has gone out before the consumer is cancelled.
            var announced: [String?] = []
            for _ in expectedAnnounced {
                announced.append(try await changes.next())
            }
            try await reached.execute()
            consumer.cancel()
            _ = await consumer.result
            return (seen: seen.withLock { $0 }, announced: announced, changes: vendor.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.seen == expectedSeen)
        #expect(actual.announced == expectedAnnounced)
    }

    @Test("The transport sends, and its work runs, in the container the vendor was made in, addressed to Split")
    func transportRunsInVendorContainer() async throws {
        let definitionsURL = try #require(Bundle.module.url(forResource: "splitChanges", withExtension: "json", subdirectory: "Fixtures"))
        let definitions = try Data(contentsOf: definitionsURL)
        let membershipsURL = try #require(Bundle.module.url(forResource: "memberships", withExtension: "json", subdirectory: "Fixtures"))
        let memberships = try Data(contentsOf: membershipsURL)
        let cachePrefix = "SplitExampleTests\(UUID().uuidString.filter(\.isLetter))"
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key", cachePrefix: cachePrefix)
        let url = try #require(URL(string: "https://sdk.split.io/api"))
        // Each definitions request: its address, whether `send` resolved the transport the test
        // registered, and whether its work did. Outside any container a resolve would crash.
        let requests = Mutex<[String: [Bool]]>([:])
        let transport = MockSplitTransport()
        given(transport).send(.any).willProduce { request in
            let address = "\(request.url?.scheme ?? "")://\(request.url?.host ?? "")\(request.url?.path ?? "")"
            let sending = Container.splitTransport() as? MockSplitTransport === transport
            let path = request.url?.path ?? ""
            let since = URLComponents(string: request.url?.absoluteString ?? "")?.queryItems?.first { $0.name == "since" }?.value ?? "-1"
            let body = if path.hasSuffix("/splitChanges") {
                since == "-1" ? definitions : Data(#"{"ff":{"d":[],"s":\#(since),"t":\#(since)},"rbs":{"d":[],"s":-1,"t":-1}}"#.utf8)
            } else if path.contains("/memberships/") {
                memberships
            } else {
                Data()
            }
            let response = HTTPURLResponse(url: request.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return DeferredTask {
                let running = Container.splitTransport() as? MockSplitTransport === transport
                requests.withLock { $0[address, default: []].append(contentsOf: [sending, running]) }
                return SplitHTTPResponse(response: response, body: body)
            }
            .eraseToAnyUnitOfWork()
        }
        // The first sync asks for the definitions since -1, then since the till that gave.
        let expected: [String: [Bool]] = [
            "https://sdk.split.io/api/splitChanges": [true, true, true, true],
            "https://sdk.split.io/api/memberships/user-1": [true, true]
        ]

        let changes = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            let sut = SplitVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return sut.changes
        }
        for try await _ in changes {}

        let actual = requests.withLock { $0.filter { $0.key.hasPrefix("https://sdk.split.io/") } }
        #expect(actual == expected)
    }

    @Test("A released vendor's changes ends")
    func releasedVendorEndsChanges() async throws {
        let configuration = try SplitConfiguration(sdkKey: "client-side-sdk-key")
        let transport = MockSplitTransport()
        let expected: String? = nil

        let actual = try await withTestContainer {
            Container.splitService.useProduction()
            Container.splitTransport.register { transport }
            Container.splitClock.register { AnyClock(TestClock()) }
            var changes = SplitVendor(configuration: configuration).changes.makeAsyncIterator()

            return try await changes.next()
        }

        #expect(actual == expected)
        verify(transport).send(.any).called(.never)
    }
}

/// Removes the SDK cache files of the suite it's on, whose cache prefixes start with
/// `SplitExampleTests`, before the suite runs and once it has.
private struct SDKCacheCleanup: SuiteTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        removeFiles()
        defer { removeFiles() }
        try await function()
    }

    private func removeFiles() {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let files = try? FileManager.default.contentsOfDirectory(atPath: caches.path)
        else {
            return
        }
        for file in files where file.hasPrefix("SplitExampleTests") {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent(file))
        }
    }
}
#endif
