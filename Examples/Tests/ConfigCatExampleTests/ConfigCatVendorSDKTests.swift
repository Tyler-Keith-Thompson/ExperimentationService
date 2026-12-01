// Tests of the SDK path: each opts into the real service with
// `Container.configCatService.useProduction()`, so a real ConfigCatClient downloads its config and
// evaluates it, and answers its requests with MockConfigCatTransport, the seam the vendor's URL
// protocol sends every request through.
//
// Fixtures/testmatrix-config_v6.json is the config ConfigCat's own Swift SDK tests its evaluation
// against: the config_v6.json its CDN served on 2026-12-01 for the SDK key
// `configcat-sdk-1/PKDVCLf-Hq-h-kCzMp-L7Q/AG6C1ngVb0CvM07un6JisQ`, which
// `Tests/ConfigCatTests/RolloutIntegrationV2Tests.swift` (swift-sdk 11.3.2) pairs with
// `Tests/ConfigCatTests/Resources/testmatrix.csv`. Fixtures/testmatrix-percentage.csv is rows of
// that matrix, copied as they are, for its two settings served by percentage options alone.
//
// Each test is self-contained: it builds its own mocks, so it can be copied into another file and
// still run. Each uses an SDK key of its own, as the SDK keeps one client per key, process-wide.
// The suite is serialized as the Statsig one is, so the SDK's clients don't overlap. Each test
// ends once its vendor's changes have ended, which the service sends after it has closed the
// client.
//
// No test sleeps: the SDK calls a refresh's completion after its request, so a start's work ends
// once the config is stored. Refreshes run on a TestClock the test advances, past the deadline the
// latest load set, so the refresh runs whether or not the vendor's loop is asleep yet.

#if canImport(ConfigCat)
import Afluent
import Clocks
@testable import ConfigCatExample
import DependencyInjection
import FeatureFlags
import Foundation
import Mockable
import Synchronization
import Testing

@Suite("ConfigCatVendor through the SDK", .serialized, .timeLimit(.minutes(1)))
struct ConfigCatVendorSDKTests {
    @Test("A setting with a targeting rule answers its rule's value for a matching context and its default for others")
    func targetingRuleThroughSDK() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "testmatrix-config_v6", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { ConfigCatHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        // stringContainsDogDefaultCat's one rule: an Email containing "@configcat.com" gets Dog.
        let matching = EvaluationContext(targetingKey: "12345", attributes: ["email": .string("joe@configcat.com")])
        let notMatching = EvaluationContext(targetingKey: "12345", attributes: ["email": .string("joe@example.com")])
        let noEmail = EvaluationContext(targetingKey: "12345")
        let expectedMatching = FlagEvaluation(value: "Dog", reason: .resolved(by: "configcat"))
        let expectedNotMatching = FlagEvaluation(value: "Cat", reason: .resolved(by: "configcat"))
        let expectedNoEmail = FlagEvaluation(value: "Cat", reason: .resolved(by: "configcat"))
        let expectedStatus = ConfigCatVendor.Status.ready

        let actual = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let vendor = ConfigCatVendor(configuration: configuration, name: "configcat")
            let sut = FlagClient(vendor: vendor)
            let flag = FeatureFlag("stringContainsDogDefaultCat", default: "none")

            try await vendor.start(for: EvaluationContext(targetingKey: "someone-else")).execute()
            return (
                matching: sut.evaluation(of: flag, in: matching),
                notMatching: sut.evaluation(of: flag, in: notMatching),
                noEmail: sut.evaluation(of: flag, in: noEmail),
                status: vendor.status,
                changes: vendor.changes
            )
        }
        // The vendor is gone: its changes end once its service has closed the client.
        for try await _ in actual.changes {}

        #expect(actual.matching == expectedMatching)
        #expect(actual.notMatching == expectedNotMatching)
        #expect(actual.noEmail == expectedNoEmail)
        #expect(actual.status == expectedStatus)
    }

    @Test("A Boolean, text, whole number and decimal setting each answer as the FlagValue case of their type")
    func settingTypesMapToFlagValues() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "testmatrix-config_v6", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { ConfigCatHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expected: [String: FlagValue?] = [
            "boolDefaultTrue": .bool(true),
            "boolDefaultFalse": .bool(false),
            "stringDefaultCat": .string("Cat"),
            "integerDefaultOne": .int(1),
            "doubleDefaultPi": .double(3.1415)
        ]

        let actual = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let sut = ConfigCatVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            var values: [String: FlagValue?] = [:]
            for key in expected.keys.sorted() {
                values.updateValue(try sut.resolve(key, in: EvaluationContext()), forKey: key)
            }
            return (values: values, changes: sut.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.values == expected)
    }

    @Test("Percentage options assign each identifier the value ConfigCat's published test matrix gives it")
    func percentageOptionsMatchTestMatrix() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "testmatrix-config_v6", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        // Rows of swift-sdk 11.3.2's Tests/ConfigCatTests/Resources/testmatrix.csv, as they are:
        // the user's Identifier, Email, Country and Custom1, then the value each setting named in
        // the header gives them. "##null##" is an attribute the user doesn't have.
        let vectorsURL = try #require(Bundle.module.url(forResource: "testmatrix-percentage", withExtension: "csv", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: vectorsURL, encoding: .utf8)
            .split(separator: "\n")
            .map { $0.split(separator: ";", omittingEmptySubsequences: false).map(String.init) }
        let header = try #require(rows.first)
        let settingKeys = Array(header.dropFirst(4))
        let vectors = rows.dropFirst()
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { ConfigCatHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        var expected: [String: FlagValue?] = [:]
        for row in vectors {
            for (offset, key) in settingKeys.enumerated() {
                expected["\(row[0]) \(key)"] = .string(row[4 + offset])
            }
        }
        let expectedCount = 32

        let actual = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let sut = ConfigCatVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext()).execute()
            var values: [String: FlagValue?] = [:]
            for row in vectors {
                var attributes: [String: FlagValue] = [:]
                for (name, value) in zip(["email", "country", header[3]], row[1 ... 3]) where !value.isEmpty && value != "##null##" {
                    attributes[name] = .string(value)
                }
                let context = EvaluationContext(targetingKey: row[0], attributes: attributes)
                for key in settingKeys {
                    values.updateValue(try sut.resolve(key, in: context), forKey: "\(row[0]) \(key)")
                }
            }
            return (values: values, changes: sut.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.values.count == expectedCount)
        #expect(actual.values == expected)
    }

    @Test("A refresh that ConfigCat answers 304 for the held ETag emits nothing on changes, and the vendor stays ready")
    func notModifiedEmitsNothing() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "testmatrix-config_v6", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey, refreshInterval: .seconds(60))
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let eTag = #""368bca3d2ee9f72671ec57f942ffefd9""#
        let fresh = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["ETag": eTag]))
        let notModified = try #require(HTTPURLResponse(url: url, statusCode: 304, httpVersion: nil, headerFields: ["ETag": eTag]))
        // ConfigCat answers 304 to a request that names the ETag it holds; the test hears of it.
        let revalidated = SingleValueSubject<Void>()
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { request in
            let isRevalidation = request.value(forHTTPHeaderField: "If-None-Match") == eTag
            if isRevalidation {
                try? revalidated.send()
            }
            let answer = isRevalidation
                ? ConfigCatHTTPResponse(response: notModified, body: Data())
                : ConfigCatHTTPResponse(response: fresh, body: body)
            return DeferredTask { answer }.eraseToAnyUnitOfWork()
        }
        let clock = TestClock()
        let flag = FeatureFlag("stringDefaultCat", default: "none")
        // The start's key goes out twice: as a key it changed, and as every key after a start.
        let expectedFirst: [String?] = ["stringDefaultCat", "stringDefaultCat"]
        let expectedAfterRefresh: [String] = []
        let expectedEvaluation = FlagEvaluation(value: "Cat", reason: .resolved(by: "ConfigCatVendor"))
        let expectedStatus = ConfigCatVendor.Status.ready

        let actual = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(clock) }
            let vendor = ConfigCatVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            // Resolving the key before the load is how the vendor learns to follow it.
            _ = sut.evaluation(of: flag)
            var changes = vendor.changes.makeAsyncIterator()
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            let first = [try await changes.next(), try await changes.next()]
            let refreshing = Task { await vendor.run() }

            await clock.advance(by: .seconds(61))
            try await revalidated.execute()
            // run() waits out the refresh it began even once cancelled, so when it returns, the
            // refresh is recorded.
            refreshing.cancel()
            await refreshing.value
            return (
                first: first,
                evaluation: sut.evaluation(of: flag),
                status: vendor.status,
                changes: changes
            )
        }
        // The vendor is gone, so its changes end, after anything the refresh would have sent.
        var afterRefresh: [String] = []
        var changes = actual.changes
        while let key = try await changes.next() {
            afterRefresh.append(key)
        }

        #expect(actual.first == expectedFirst)
        #expect(afterRefresh == expectedAfterRefresh)
        #expect(actual.evaluation == expectedEvaluation)
        #expect(actual.status == expectedStatus)
    }

    @Test("A refresh that downloads a changed config emits the key whose value changed, and not the one that kept its value")
    func refreshEmitsChangedSetting() async throws {
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey, refreshInterval: .seconds(60))
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let closed = Data(#"""
            {"f": {"new_checkout": {"t": 0, "v": {"b": false}, "i": "a1"},
                   "dark_mode": {"t": 0, "v": {"b": true}, "i": "b1"}}}
            """#.utf8)
        let open = Data(#"""
            {"f": {"new_checkout": {"t": 0, "v": {"b": true}, "i": "a2"},
                   "dark_mode": {"t": 0, "v": {"b": true}, "i": "b1"}}}
            """#.utf8)
        // The first download gets new_checkout closed, every later one open.
        let downloads = Mutex(0)
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            let count = downloads.withLock { downloads in
                downloads += 1
                return downloads
            }
            let body = count > 1 ? open : closed
            return DeferredTask { ConfigCatHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let clock = TestClock()
        let checkout = FeatureFlag("new_checkout", default: false)
        let darkMode = FeatureFlag("dark_mode", default: false)
        // The start sends each key twice: the ones it changed, then every key after a start.
        let expectedFirst: [String?] = ["dark_mode", "new_checkout", "dark_mode", "new_checkout"]
        let expectedRefreshed: [String] = ["new_checkout"]
        let expectedBefore = FlagEvaluation(value: false, reason: .resolved(by: "ConfigCatVendor"))
        let expectedAfter = FlagEvaluation(value: true, reason: .resolved(by: "ConfigCatVendor"))

        let actual = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(clock) }
            let vendor = ConfigCatVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            _ = sut.evaluation(of: checkout)
            _ = sut.evaluation(of: darkMode)
            var changes = vendor.changes.makeAsyncIterator()
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            var first: [String?] = []
            for _ in expectedFirst {
                first.append(try await changes.next())
            }
            let before = sut.evaluation(of: checkout)
            let refreshing = Task { await vendor.run() }

            await clock.advance(by: .seconds(61))
            let refreshed = try await changes.next()
            refreshing.cancel()
            await refreshing.value
            return (
                first: first,
                before: before,
                refreshed: refreshed,
                after: sut.evaluation(of: checkout),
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

    @Test("A key the config doesn't have resolves to nil, so a client asks its next vendor, then the default")
    func missingKeyFallsThrough() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "testmatrix-config_v6", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { ConfigCatHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedAbsent: FlagValue? = nil
        let expectedNext = FlagEvaluation(value: true, reason: .resolved(by: "bundled"))
        let expectedDefault = FlagEvaluation(value: false, reason: .default)

        let actual = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let vendor = ConfigCatVendor(configuration: configuration)
            let sut = FlagClient(vendors: [vendor, StaticVendor(["retired_flag": .bool(true)], name: "bundled")])

            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (
                absent: try vendor.resolve("unknown_flag", in: EvaluationContext(targetingKey: "user-1")),
                next: sut.evaluation(of: FeatureFlag("retired_flag", default: false)),
                fallback: sut.evaluation(of: FeatureFlag("unknown_flag", default: false)),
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
        let fixture = try #require(Bundle.module.url(forResource: "testmatrix-config_v6", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let malformed = Data("<html>Service Unavailable</html>".utf8)
        // ConfigCat answers well until the test says otherwise.
        let failing = Mutex(false)
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            let body = failing.withLock { $0 } ? malformed : body
            return DeferredTask { ConfigCatHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let expectedFailure = ConfigCatVendor.Failure.malformedResponse
        let expectedStatus = ConfigCatVendor.Status.stale(.malformedResponse)
        let expected = FlagEvaluation(value: "Cat", reason: .resolved(by: "ConfigCatVendor"))

        let actual = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let vendor = ConfigCatVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)
            try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            failing.withLock { $0 = true }

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (
                evaluation: sut.evaluation(of: FeatureFlag("stringDefaultCat", default: "none")),
                status: vendor.status,
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test(
        "A config response the SDK can't use fails the first start with its reason, and flags get their defaults for a vendor failure",
        arguments: [
            (500, #"{"error": "internal"}"#, ConfigCatVendor.Failure.serverError),
            (503, "Service Unavailable", .serverError),
            (200, "<html>Service Unavailable</html>", .malformedResponse),
            (403, "Forbidden", .invalidSDKKey),
            (404, "Not Found", .invalidSDKKey),
            (429, "Too Many Requests", .rateLimited),
            (400, "Bad Request", .unexpectedStatus)
        ]
    )
    func failedResponse(statusCode: Int, body: String, expectedFailure: ConfigCatVendor.Failure) async throws {
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil))
        let data = Data(body.utf8)
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { ConfigCatHTTPResponse(response: response, body: data) }.eraseToAnyUnitOfWork()
        }
        let expectedStatus = ConfigCatVendor.Status.failed(expectedFailure)
        let expected = FlagEvaluation(value: false, reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let vendor = ConfigCatVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (
                evaluation: sut.evaluation(of: FeatureFlag("boolDefaultTrue", default: false)),
                status: vendor.status,
                changes: vendor.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.evaluation == expected)
        #expect(actual.status == expectedStatus)
    }

    @Test(
        "A config request that gets no response fails the start with unreachable, or timedOut when it timed out",
        arguments: [
            (URLError.Code.notConnectedToInternet, ConfigCatVendor.Failure.unreachable),
            (.cannotConnectToHost, .unreachable),
            (.timedOut, .timedOut)
        ]
    )
    func transportFailure(code: URLError.Code, expectedFailure: ConfigCatVendor.Failure) async throws {
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { throw URLError(code) }.eraseToAnyUnitOfWork()
        }
        let expectedStatus = ConfigCatVendor.Status.failed(expectedFailure)
        let expected = FlagEvaluation(value: false, reason: .error(.vendorFailure))

        let actual = await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let vendor = ConfigCatVendor(configuration: configuration)
            let sut = FlagClient(vendor: vendor)

            await #expect(throws: expectedFailure) {
                try await vendor.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (
                evaluation: sut.evaluation(of: FeatureFlag("boolDefaultTrue", default: false)),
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
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { throw error }.eraseToAnyUnitOfWork()
        }
        // The session's request timeout is 60 seconds, past the suite's time limit, so a request
        // left unanswered fails the test rather than timing out as timedOut.
        let expectedFailure = ConfigCatVendor.Failure.unreachable
        let expectedStatus = ConfigCatVendor.Status.failed(.unreachable)

        let actual = await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let sut = ConfigCatVendor(configuration: configuration)

            await #expect(throws: expectedFailure) {
                try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            }
            return (status: sut.status, changes: sut.changes)
        }
        for try await _ in actual.changes {}

        #expect(actual.status == expectedStatus)
    }

    @Test("A vendor made while another holds its SDK key's client fails its loads with sdkKeyInUse, and loads once that one is released")
    func sdkKeyInUse() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "testmatrix-config_v6", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { ConfigCatHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        let flag = FeatureFlag("stringDefaultCat", default: "none")
        let expectedFailure = ConfigCatVendor.Failure.sdkKeyInUse
        let expectedBlockedStatus = ConfigCatVendor.Status.failed(.sdkKeyInUse)
        let expectedBlocked = FlagEvaluation(value: "none", reason: .error(.vendorFailure))
        let expectedFirst = FlagEvaluation(value: "Cat", reason: .resolved(by: "first"))
        let expectedReplacementStatus = ConfigCatVendor.Status.ready
        let expectedReplacement = FlagEvaluation(value: "Cat", reason: .resolved(by: "replacement"))

        let actual = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let replacement: ConfigCatVendor
            let blockedStatus: ConfigCatVendor.Status
            let blocked: FlagEvaluation<String>
            let firstEvaluation: FlagEvaluation<String>
            let firstChanges: AnyAsyncSequence<String>
            do {
                let first = ConfigCatVendor(configuration: configuration, name: "first")
                try await first.start(for: EvaluationContext(targetingKey: "user-1")).execute()
                // Made before the first is released, as an app replacing a vendor would.
                replacement = ConfigCatVendor(configuration: configuration, name: "replacement")

                await #expect(throws: expectedFailure) {
                    try await replacement.start(for: EvaluationContext(targetingKey: "user-1")).execute()
                }
                blockedStatus = replacement.status
                blocked = FlagClient(vendor: replacement).evaluation(of: flag)
                firstEvaluation = FlagClient(vendor: first).evaluation(of: flag)
                firstChanges = first.changes
            }
            // The first is released: its changes end once its service has closed its client.
            for try await _ in firstChanges {}
            let sut = FlagClient(vendor: replacement)
            try await replacement.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return (
                blockedStatus: blockedStatus,
                blocked: blocked,
                first: firstEvaluation,
                replacementStatus: replacement.status,
                replacement: sut.evaluation(of: flag),
                changes: replacement.changes
            )
        }
        for try await _ in actual.changes {}

        #expect(actual.blockedStatus == expectedBlockedStatus)
        #expect(actual.blocked == expectedBlocked)
        #expect(actual.first == expectedFirst)
        #expect(actual.replacementStatus == expectedReplacementStatus)
        #expect(actual.replacement == expectedReplacement)
    }

    @Test(
        "Starting for another context brings a consumer of the empty context to the new context's value, and re-sends every followed key",
        arguments: [true, false]
    )
    func contextSwitchReachesConsumers(secondUserMatches: Bool) async throws {
        let fixture = try #require(Bundle.module.url(forResource: "testmatrix-config_v6", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            DeferredTask { ConfigCatHTTPResponse(response: response, body: body) }.eraseToAnyUnitOfWork()
        }
        // stringContainsDogDefaultCat gives Dog to an Email containing "@configcat.com", else Cat.
        let flag = FeatureFlag("stringContainsDogDefaultCat", default: "none")
        let firstUser = EvaluationContext(targetingKey: "user-1", attributes: ["email": .string("ada@configcat.com")])
        let secondUser = EvaluationContext(
            targetingKey: "user-2",
            attributes: ["email": .string(secondUserMatches ? "grace@configcat.com" : "grace@example.com")]
        )
        let seen = Mutex<[String]>([])
        let listening = SingleValueSubject<Void>()
        let reached = SingleValueSubject<Void>()
        let expectedFinal = secondUserMatches ? "Dog" : "Cat"
        let expectedSeen = secondUserMatches ? ["Dog"] : ["Dog", "Cat"]
        // The key when its value changed, then every key, after a switch.
        let expectedAnnounced: [String?] = secondUserMatches
            ? ["stringContainsDogDefaultCat"]
            : ["stringContainsDogDefaultCat", "stringContainsDogDefaultCat"]

        let actual = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let vendor = ConfigCatVendor(configuration: configuration)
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

    @Test("The transport sends, and its work runs, in the container the vendor was made in")
    func transportRunsInVendorContainer() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "testmatrix-config_v6", withExtension: "json", subdirectory: "Fixtures"))
        let body = try Data(contentsOf: fixture)
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let url = try #require(URL(string: "https://cdn-global.configcat.com/configuration-files/\(sdkKey)/config_v6.json"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        // Each resolve of the transport's own factory, from inside `send` and inside its work:
        // whether it gave the transport the test registered. Outside any container it would crash.
        let resolves = Mutex<[Bool]>([])
        let transport = MockConfigCatTransport()
        given(transport).send(.any).willProduce { _ in
            let sending = Container.configCatTransport() as? MockConfigCatTransport === transport
            resolves.withLock { $0.append(sending) }
            return DeferredTask {
                let running = Container.configCatTransport() as? MockConfigCatTransport === transport
                resolves.withLock { $0.append(running) }
                return ConfigCatHTTPResponse(response: response, body: body)
            }
            .eraseToAnyUnitOfWork()
        }
        let expected = [true, true]

        let changes = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            let sut = ConfigCatVendor(configuration: configuration)

            try await sut.start(for: EvaluationContext(targetingKey: "user-1")).execute()
            return sut.changes
        }
        for try await _ in changes {}

        let actual = resolves.withLock { $0 }
        #expect(actual == expected)
    }

    @Test("A released vendor's changes ends")
    func releasedVendorEndsChanges() async throws {
        let sdkKey = "configcat-sdk-1/\(UUID().uuidString.prefix(22))/\(UUID().uuidString.prefix(22))"
        let configuration = try ConfigCatConfiguration(sdkKey: sdkKey)
        let transport = MockConfigCatTransport()
        let expected: String? = nil

        let actual = try await withTestContainer {
            Container.configCatService.useProduction()
            Container.configCatTransport.register { transport }
            Container.configCatClock.register { AnyClock(TestClock()) }
            var changes = ConfigCatVendor(configuration: configuration).changes.makeAsyncIterator()

            return try await changes.next()
        }

        #expect(actual == expected)
        verify(transport).send(.any).called(.never)
    }
}
#endif
