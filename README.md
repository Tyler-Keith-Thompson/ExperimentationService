# ExperimentationService

A vendor-agnostic experimentation service for Swift: feature flags, A/B tests and experiments behind one typed API, on Apple platforms, Linux, Android, Windows and WebAssembly. Values and their changes arrive through [Afluent](https://github.com/Tyler-Keith-Thompson/Afluent) streams; a feature flag can lock in its value so a feature that has started keeps it; circuit breakers shut off a misbehaving feature; overrides sit on top of whatever the vendor says; a [DebugDrawer](https://github.com/Tyler-Keith-Thompson/DebugDrawer) plugin shows and overrides all of it in the app; and adapters connect many vendors, so no app is tied to one.

[Documentation](https://tyler-keith-thompson.github.io/ExperimentationService/documentation/)

## Installation

ExperimentationService requires Swift 6.4. Where each module builds:

| Platform | Modules |
|---|---|
| macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2 or later | All |
| Linux | All; `FeatureFlagsDebugDrawer` builds empty |
| Android | All but `FeatureFlagsTraffluent`; `FeatureFlagsDebugDrawer` builds empty |
| Windows | All but `FeatureFlagsTraffluent`; `FeatureFlagsDebugDrawer` builds empty |
| WebAssembly (WASI) | `FeatureFlags`, `JSONVendorModule` and `FeatureFlagsTesting`; `FeatureFlagsDebugDrawer` builds empty |

```swift
dependencies: [
    .package(url: "https://github.com/Tyler-Keith-Thompson/ExperimentationService", from: "0.0.1"),
],
```

Then add a product to your target, either the umbrella or individual modules:

```swift
.target(name: "MyApp", dependencies: [
    .product(name: "ExperimentationService", package: "ExperimentationService"),
    // or, for example:
    // .product(name: "FeatureFlags", package: "ExperimentationService"),
]),
```

## Usage

Every example here is a test in `Tests/ExperimentationServiceTests`, so it cannot drift from the code.

```swift
import ExperimentationService

let newCheckout = FeatureFlag("new-checkout", default: false)
let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
print(client.value(of: newCheckout))  // true
```

The [guides](https://tyler-keith-thompson.github.io/ExperimentationService/documentation/experimentationservice/gettingstarted) cover precedence, locking, circuit breakers, writing a vendor, reporting exposures and server-side use.

## Modules

| Module | Holds |
|---|---|
| `ExperimentationService` | The umbrella: `import ExperimentationService` imports `FeatureFlags`, `JSONVendorModule` and `OFREPVendorModule` |
| `FeatureFlags` | `FeatureFlag`, `Experiment`, `Vendor`, `StaticVendor`, `OverrideStore`, `LockStore`, `CircuitBreaker` and `FlagClient`: typed flags and experiments that one or more vendors resolve in priority order, overrides above the vendors, values locked in for each user while a feature runs, circuit breakers that shut a feature off above everything, defaults below it, and streams of their values as they change |
| `JSONVendorModule` | `JSONVendor`: a vendor that answers from a JSON document of flag values, a file you bundle or bytes you download, and reports the keys a reload changes |
| `OFREPVendorModule` | `OFREPVendor`: a vendor that evaluates flags through the OpenFeature Remote Evaluation Protocol (flagd, GO Feature Flag and other OFREP servers), for its own context or any other a server asks about, answers from what it fetched, refreshes on a clock and reports the keys a refresh changes |
| `FeatureFlagsTesting` | `TestVendor` and the `flagValues` trait: flag values your tests set, change and pin for one test; `VendorConformance`, a check that a vendor you write keeps the rules of `Vendor` (add it to test targets; `import ExperimentationService` leaves it out) |
| `FeatureFlagsDebugDrawer` | `FlagClientProvider` and `CircuitBreakersPlugin`: [DebugDrawer](https://github.com/Tyler-Keith-Thompson/DebugDrawer) plugins that show why each flag and experiment has its value, override them, and trip or reset circuit breakers, listing every one the app registers through [LinkerSets](https://github.com/Tyler-Keith-Thompson/LinkerSets) (Apple platforms; `import ExperimentationService` leaves it out) |
| `FeatureFlagsTraffluent` | `TrackerExposureReporter` and `FlagExposed`: each flag and experiment value your app reads, tracked as a typed [Traffluent](https://github.com/Tyler-Keith-Thompson/Traffluent) event, once for each run of equal reads (`import ExperimentationService` leaves it out) |

## Development

Bazel is the development build; SwiftPM is the published package. Both are generated from
`scripts/modules.py`.

| Command | Does |
|---|---|
| `just test` | Build and run every test |
| `just verify` | The tests under Bazel and under SwiftPM |
| `just modules` | Regenerate `Package.swift` and every `BUILD.bazel` |
| `just docs` | The DocC site into `.build/docs` |
| `just bench` | The benchmarks (`Benchmarks/README.md`) |
| `just lint` | SwiftLint and a11y-check over every first-party target |
| `just record-snapshots` | Every snapshot reference, re-recorded into the workspace |
| `just generate` | An Xcode project from the Bazel graph, in `xcode/` |

`AGENTS.md` describes the layout, the workflow and the house rules; `docs/agents/` holds its
step-by-step how-tos.

## License

Apache 2.0. See `LICENSE`.
