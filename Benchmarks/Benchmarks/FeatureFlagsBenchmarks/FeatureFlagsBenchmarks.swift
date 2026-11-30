import Benchmark
import FeatureFlags

let benchmarks: @Sendable () -> Void = {
    Benchmark.defaultConfiguration.metrics = [.wallClock, .mallocCountTotal]
    Benchmark.defaultConfiguration.maxDuration = .seconds(2)

    let keys = (0 ..< 1_000).map { "flag-\($0)" }
    let values = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0.isMultiple(of: 2)) })
    let flags = keys.map { FeatureFlag($0, default: false) }
    let client = FlagClient(vendor: StaticVendor(values.mapValues(FlagValue.bool)))

    // The hand-written form the library must keep pace with.
    Benchmark("FeatureFlags: BASELINE dictionary lookup with a fallback") { benchmark in
        for _ in benchmark.scaledIterations {
            for key in keys {
                blackHole(values[key] ?? false)
            }
        }
    }

    Benchmark("FeatureFlags: FlagClient.value(of:) for Bool flags from a StaticVendor") { benchmark in
        for _ in benchmark.scaledIterations {
            for flag in flags {
                blackHole(client.value(of: flag))
            }
        }
    }
}
