// Property tests against a naive reference: the dictionary a bulk response was written from, and
// a set comparison of two of them. Each test is self-contained; see OFREPVendorTests.swift.

import Afluent
import Clocks
import DependencyInjection
import ExperimentationServiceTestSupport
import FeatureFlags
import Foundation
import RESTService
import RESTServiceURLSession
import Mockable
import OFREPVendorModule
import PropertyBased
import Testing

@Suite("OFREPVendor: properties", .timeLimit(.minutes(1)))
struct OFREPVendorPropertyTests {
    @Test("Values written into a bulk response resolve back as they were, and other keys to nil", .tags(.randomized))
    func roundTrip() async {
        // Doubles get a fraction (n + 0.5), since JSON writes a whole double as an int.
        let leaf = Gen.oneOf(
            Gen.always(FlagValue.null),
            Gen.bool().map(FlagValue.bool),
            Gen.int(in: -1_000_000 ... 1_000_000).map(FlagValue.int),
            Gen.int(in: -1_000_000 ... 1_000_000).map { FlagValue.double(Double($0) + 0.5) },
            Gen.lowercaseLetter.string(of: 0 ... 6).map(FlagValue.string)
        )
        let key = Gen.lowercaseLetter.string(of: 0 ... 4)
        let value = Gen.oneOf(
            leaf,
            leaf.array(of: 0 ... 3).map(FlagValue.list),
            zip(key, leaf).dictionary(ofAtMost: 0 ... 3).map(FlagValue.structure)
        )
        let documents = zip(key, value).dictionary(ofAtMost: 0 ... 6)
        await propertyCheck(count: 100, input: documents) { values in
            let baseURL = try #require(URL(string: "https://flags.example.com"))
            // Naive: a key no generated key equals ("-" isn't a lowercase letter) is unknown.
            let expected = values.mapValues(Optional.some).merging(["-": nil]) { value, _ in value }
            let entries = values.keys.sorted().map { ["key": FlagValue.string($0), "value": values[$0] ?? .null] }
            let body = try JSONEncoder().encode(["flags": entries])
            let restService = MockRESTService()
            given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                DeferredTask { RESTServiceResponse(data: body, response: HTTPResponse(status: .ok), url: url) }
            }

            let actual = try await withTestContainer {
                Container.RESTService.register { _ in restService }
                Container.ofrepVendorSession.useProduction()
                Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
                Container.ofrepVendorClock.register { AnyClock(TestClock()) }
                let sut = OFREPVendor(baseURL: baseURL)
                try await sut.refresh().execute()
                return try expected.keys.reduce(into: [String: FlagValue?]()) { resolved, key in
                    resolved.updateValue(try sut.resolve(key, in: EvaluationContext()), forKey: key)
                }
            }

            #expect(actual == expected)
        }
    }

    @Test("A refresh reports exactly the keys whose values differ, sorted", .tags(.randomized))
    func refreshReportsDifference() async {
        let key = Gen.element(of: ["a", "b", "c", "d", "e"]).map { $0! }
        let value = Gen.oneOf(
            Gen.int(in: 0 ... 2).map(FlagValue.int),
            Gen.bool().map(FlagValue.bool)
        )
        let documents = zip(key, value).dictionary(ofAtMost: 0 ... 5)
        await propertyCheck(count: 100, input: documents, documents) { old, new in
            let baseURL = try #require(URL(string: "https://flags.example.com"))
            // Naive: every key of either response, kept when the two disagree, then a marker key
            // only the third response changes, which no generated key equals.
            let expected = Set(old.keys).union(new.keys).sorted().filter { old[$0] != new[$0] } + ["marker"]
            func body(_ values: [String: FlagValue], marker: Int) throws -> Data {
                var marked = values
                marked["marker"] = .int(marker)
                let entries = marked.keys.sorted().map { ["key": FlagValue.string($0), "value": marked[$0] ?? .null] }
                return try JSONEncoder().encode(["flags": entries])
            }
            let first = try body(old, marker: 0)
            let second = try body(new, marker: 0)
            let third = try body(new, marker: 1)
            let restService = MockRESTService()
            given(restService)
                .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                    DeferredTask { RESTServiceResponse(data: first, response: HTTPResponse(status: .ok), url: url) }
                }
                .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                    DeferredTask { RESTServiceResponse(data: second, response: HTTPResponse(status: .ok), url: url) }
                }
                .request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, _, _ in
                    DeferredTask { RESTServiceResponse(data: third, response: HTTPResponse(status: .ok), url: url) }
                }

            let actual = try await withTestContainer {
                Container.RESTService.register { _ in restService }
                Container.ofrepVendorSession.useProduction()
                Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
                Container.ofrepVendorClock.register { AnyClock(TestClock()) }
                let sut = OFREPVendor(baseURL: baseURL)
                try await sut.refresh().execute()
                var iterator = sut.changes.makeAsyncIterator()

                try await sut.refresh().execute()
                try await sut.refresh().execute()
                var reported = [String]()
                while let changed = try await iterator.next() {
                    reported.append(changed)
                    if changed == "marker" { break }
                }
                return reported
            }

            #expect(actual == expected)
        }
    }
}
