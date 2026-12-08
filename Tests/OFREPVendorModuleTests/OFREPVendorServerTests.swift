// A FlagClient over an OFREPVendor and the in-memory stores, serving many contexts at once as a
// server does. Each test is self-contained; see OFREPVendorTests.swift.
//
// No test sleeps: every task prepares its context before it evaluates, so each awaits its own
// fetch, and the server's answer for a context depends on its targeting key alone, so the result
// is the same whatever order the tasks run in.

import Afluent
import Clocks
import DependencyInjection
import FeatureFlags
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RESTService
import RESTServiceURLSession
import HTTPTypes
import Mockable
import OFREPVendorModule
import Synchronization
import Testing

@Suite("OFREPVendor: serving many contexts through one client", .timeLimit(.minutes(1)))
struct OFREPVendorServerTests {
    @Test("Many contexts at once each get their own value and lock, fetched once each, with none leaking into another")
    func concurrentContextsStayApart() async throws {
        /// What one request served a subject: the value its lock holds, and a flag it read unlocked.
        struct Served: Hashable, Sendable {
            var locked: Int
            var title: String
        }
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let subjects = 0 ..< 64
        let requests = Mutex<[Int: Int]>([:])
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            // The server answers each subject with its own number, read from the body's targeting key.
            let json = try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: [String: String]]
            let subject = json?["context"]?["targetingKey"].flatMap { Int($0.dropFirst("user-".count)) } ?? -1
            requests.withLock { $0[subject, default: 0] += 1 }
            return DeferredTask {
                RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": \#(subject)}, {"key": "title", "value": "user-\#(subject)"}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let locks = InMemoryLockStore()
        let limit = FeatureFlag("limit", default: -1)
        let title = FeatureFlag("title", default: "")
        let expected = Dictionary(uniqueKeysWithValues: subjects.map { ($0, Served(locked: $0, title: "user-\($0)")) })
        let expectedRequests = Dictionary(uniqueKeysWithValues: subjects.map { ($0, 1) })

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = FlagClient(vendor: OFREPVendor(baseURL: baseURL), locks: locks)

            return await withTaskGroup(of: (Int, Served).self) { group in
                for subject in subjects {
                    group.addTask {
                        let context = EvaluationContext(targetingKey: "user-\(subject)")
                        await sut.prepare(for: context)
                        let locked = sut.lock(limit, in: context)
                        return (subject, Served(locked: locked, title: sut.value(of: title, in: context)))
                    }
                }
                var served: [Int: Served] = [:]
                for await (subject, result) in group {
                    served[subject] = result
                }
                return served
            }
        }

        #expect(actual == expected)
        #expect(requests.withLock { $0 } == expectedRequests)
        for subject in subjects {
            let expectedLock: LockedValue? = .value(.int(subject))
            #expect(locks.value(for: LockKey(flagKey: "limit", targetingKey: "user-\(subject)")) == expectedLock)
        }
        #expect(locks.value(for: LockKey(flagKey: "limit")) == nil)
    }

    @Test("Ending every other subject's session at once leaves each remaining subject's lock its own")
    func concurrentSessionEndsStayApart() async throws {
        let baseURL = try #require(URL(string: "https://flags.example.com"))
        let subjects = 0 ..< 64
        let restService = MockRESTService()
        given(restService).request(.any, method: .any, body: .any, requestModifier: .any).willProduce { url, _, body, _ in
            let json = try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: [String: String]]
            let subject = json?["context"]?["targetingKey"].flatMap { Int($0.dropFirst("user-".count)) } ?? -1
            return DeferredTask {
                RESTServiceResponse(
                    data: Data(#"{"flags": [{"key": "limit", "value": \#(subject)}]}"#.utf8),
                    response: HTTPResponse(status: .ok),
                    url: url
                )
            }
        }
        let limit = FeatureFlag("limit", default: -1)
        let expected = Dictionary(uniqueKeysWithValues: subjects.map { subject in
            let reason: FlagEvaluation<Int>.Reason = subject.isMultiple(of: 2) ? .resolved(by: "OFREPVendor") : .locked
            return (subject, FlagEvaluation(value: subject, reason: reason))
        })

        let actual = await withTestContainer {
            Container.RESTService.register { _ in restService }
            Container.ofrepVendorSession.useProduction()
            Container.RESTServiceURLSessionTransport.register { { _ in MockRESTServiceTransport() } }
            Container.ofrepVendorClock.register { AnyClock(TestClock()) }
            let sut = FlagClient(vendor: OFREPVendor(baseURL: baseURL))

            return await withTaskGroup(of: (Int, FlagEvaluation<Int>).self) { group in
                for subject in subjects {
                    group.addTask {
                        let context = EvaluationContext(targetingKey: "user-\(subject)")
                        await sut.prepare(for: context)
                        sut.lock(limit, in: context)
                        if subject.isMultiple(of: 2) {
                            sut.unlockAll(in: context)
                        }
                        return (subject, sut.evaluation(of: limit, in: context))
                    }
                }
                var evaluations: [Int: FlagEvaluation<Int>] = [:]
                for await (subject, evaluation) in group {
                    evaluations[subject] = evaluation
                }
                return evaluations
            }
        }

        #expect(actual == expected)
    }
}
