// Each test is self-contained; see FlagClientTests.swift. No test sleeps: each stream has given
// its first element before anything changes, and giving it subscribes the stream to the client's
// changes, so every change after it is heard.
//
// These pin that FlagClient's streams are Sendable, which swift-async-algorithms' operators and
// Afluent's eraseToAnyAsyncSequence() require: a stream that stopped being Sendable fails to
// compile here.

import Afluent
import AsyncAlgorithms
import FeatureFlags
import Testing

@Suite("FlagClient's streams composed with other operators", .timeLimit(.minutes(1)))
struct FlagClientStreamCompositionTests {
    private enum CheckoutLayout: String, Codable, FlagValueConvertible {
        case control, stepped
    }

    private enum Change: Hashable, Sendable {
        case flag(Bool)
        case breaker(CircuitBreaker.State)
        case variant(CheckoutLayout)
    }

    // swift-async-algorithms' `merge` traps on WASI: DequeModule's first `Deque` crashes there, as
    // swift-collections makes its empty storage immortal through `_swift_stdlib_immortalize`,
    // which Swift 6.4.3's WebAssembly runtime defines with another signature. So this test runs
    // everywhere else.
    #if !os(WASI)
    @Test("merge interleaves a flag's values, a breaker's states and an experiment's variants")
    func mergesTheThreeStreams() async throws {
        let flag = FeatureFlag("new-checkout", default: false)
        let breaker = CircuitBreaker("payments")
        let experiment = Experiment("checkout-layout", control: CheckoutLayout.control)
        let sut = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true), "checkout-layout": .string("stepped")])
        )
        let expectedFirst: Set<Change> = [.flag(true), .breaker(.reset), .variant(.stepped)]
        let expectedAfterTrip: Change? = .breaker(.tripped([.code]))
        var iterator = merge(
            sut.values(of: flag).map { Change.flag($0) },
            sut.states(of: breaker).map { Change.breaker($0) },
            sut.variants(of: experiment).map { Change.variant($0) }
        )
        .makeAsyncIterator()
        var actualFirst = Set<Change>()
        for _ in 0..<expectedFirst.count {
            if let change = try await iterator.next() {
                actualFirst.insert(change)
            }
        }

        sut.trip(breaker)
        let actualAfterTrip = try await iterator.next()

        #expect(actualFirst == expectedFirst)
        #expect(actualAfterTrip == expectedAfterTrip)
    }
    #endif

    @Test("eraseToAnyAsyncSequence erases a flag's values and keeps them")
    func erasesValues() async throws {
        let flag = FeatureFlag("new-checkout", default: false)
        let vendor = StaticVendor(["new-checkout": .bool(false)])
        let sut = FlagClient(vendor: vendor)
        let expectedInitial: Bool? = false
        let expectedUpdated: Bool? = true
        let erased: AnyAsyncSequence<Bool> = sut.values(of: flag).eraseToAnyAsyncSequence()
        var iterator = erased.makeAsyncIterator()
        let actualInitial = try await iterator.next()

        vendor.updateValue(.bool(true), forKey: "new-checkout")
        let actualUpdated = try await iterator.next()

        #expect(actualInitial == expectedInitial)
        #expect(actualUpdated == expectedUpdated)
    }
}
