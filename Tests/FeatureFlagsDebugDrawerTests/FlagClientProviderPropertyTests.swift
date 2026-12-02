// The tests run on the Mac; Linux builds this target empty, without DebugDrawer.
// Property tests against a naive reference: the value set through the drawer is the value read.
#if os(macOS)
import DebugDrawerFeatureFlagsPlugin
import ExperimentationServiceTestSupport
import FeatureFlags
import FeatureFlagsDebugDrawer
import PropertyBased
import Testing

@Suite("FlagClientProvider: properties", .timeLimit(.minutes(1)))
struct FlagClientProviderPropertyTests {
    @Test("A whole number set through the drawer is the Int flag's value, and the value the drawer reads back", .tags(.randomized))
    func intRoundTrip() async {
        let number = Gen.int(in: -1_000_000 ... 1_000_000)
        await propertyCheck(count: 500, input: number) { number in
            let retries = FeatureFlags.FeatureFlag("retries", default: 0)
            let client = FlagClient(vendors: [])
            // The provider has one entry, so it never throws.
            let sut = try? FlagClientProvider(client: client, entries: [.flag(retries)])

            sut?.setOverride(.number(Double(number)), forKey: "retries")

            #expect(client.value(of: retries) == number)
            #expect(sut?.currentValue(forKey: "retries") == .number(Double(number)))
        }
    }

    @Test("A Double flag takes any finite number set through the drawer, and an Int flag only a whole one", .tags(.randomized))
    func numbersMatchReference() async {
        let number = Gen.double(in: -1_000 ... 1_000)
        await propertyCheck(count: 500, input: number) { number in
            let retries = FeatureFlags.FeatureFlag("retries", default: 0)
            let discount = FeatureFlags.FeatureFlag("discount", default: 0.0)
            let client = FlagClient(vendors: [])
            let sut = try? FlagClientProvider(client: client, entries: [.flag(retries), .flag(discount)])
            // Naive: a number is whole when it has no fraction.
            let expectedRetries = number == number.rounded() ? Int(number) : 0

            sut?.setOverride(.number(number), forKey: "retries")
            sut?.setOverride(.number(number), forKey: "discount")

            #expect(client.value(of: retries) == expectedRetries)
            #expect(client.value(of: discount) == number)
        }
    }
}
#endif
