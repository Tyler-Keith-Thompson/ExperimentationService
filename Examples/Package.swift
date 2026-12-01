// swift-tools-version: 6.4
import PackageDescription

// The example apps, in their own package so the published library never depends on what they use.
// It depends on the library by path. Hand-written, unlike the root manifest: scripts/modules.py
// doesn't generate it. `just examples-test` tests it; see Examples/README.md.

// Bazel's files sit beside the sources the Apple apps build (Examples/Apps/ExampleApp).
let bazelFiles = ["BUILD.bazel"]

let applePlatforms: [Platform] = [.macOS, .macCatalyst, .iOS, .tvOS, .watchOS, .visionOS]

// Unleash's SDK builds for Apple platforms alone: it uses URLSession without FoundationNetworking
// and Combine's ObservableObject. LaunchDarkly's does too: its manifest names only Apple platforms,
// and it reaches for SystemConfiguration and the platforms' UI frameworks. PostHog's imports Darwin
// for its storage. Statsig's names only Apple platforms and needs Objective-C's runtime for its
// `@objc` listener protocol. ConfigCat's imports os.log, and calls URLSession without
// FoundationNetworking. Split's keeps its cache in Core Data and hashes with CommonCrypto. So all
// six are declared on an Apple host alone, as the root manifest does its Apple-only packages, and
// each example's sources and tests sit under `#if canImport(<SDK module>)`, which leaves them empty
// on Linux. DebugDrawer and ViewInspector are the root manifest's Apple-only packages too: the
// example screen's tests drive the drawer's Feature Flags plugin and inspect the screen, under
// `#if canImport(SwiftUI)`.
#if canImport(Darwin)
let appleOnlyDependencies: [Package.Dependency] = [
    // The same requirements as the root manifest's, so both resolve one version of each.
    .package(url: "https://github.com/Tyler-Keith-Thompson/DebugDrawer", .upToNextMinor(from: "0.1.5")),
    .package(url: "https://github.com/nalexn/ViewInspector", .upToNextMinor(from: "0.10.5")),
    .package(url: "https://github.com/Unleash/unleash-proxy-client-swift", from: "2.5.2"),
    .package(url: "https://github.com/launchdarkly/ios-client-sdk", from: "11.8.1"),
    // LaunchDarkly's stream library, whose handler types the LaunchDarkly tests drive. The SDK pins
    // it exactly, so this resolves to the SDK's version.
    .package(url: "https://github.com/LaunchDarkly/swift-eventsource.git", from: "3.4.0"),
    // No traits: the example reads flags, so it leaves out session replay, crash reporting and
    // surveys, and the libraries PostHog vendors for them.
    .package(url: "https://github.com/PostHog/posthog-ios", from: "4.2.1", traits: []),
    // statsig-kit is Statsig's client SDK for Apple platforms, which reads a precomputed
    // /v1/initialize response; swift-on-device-evaluations-sdk evaluates rules on the device instead.
    .package(url: "https://github.com/statsig-io/statsig-kit", from: "1.62.10"),
    // Exact: the tests' percentage vectors pin the SDK's bucketing, so a newer SDK is taken on
    // purpose, with the tests run against it.
    .package(url: "https://github.com/configcat/swift-sdk", exact: "11.3.2"),
    // Exact, as ConfigCat's is: the tests' MurmurHash3 vectors pin the SDK's bucketing.
    .package(url: "https://github.com/splitio/ios-client", exact: "3.8.2"),
    // The Split example's reverse proxy: the SDK sends over a URLSession it makes itself, which
    // nothing outside it can configure, so the vendor points the SDK's endpoints at a loopback HTTP
    // server of its own. Only the Split example uses it, so it's declared beside that SDK.
    .package(url: "https://github.com/apple/swift-nio", from: "2.105.2"),
]

func appleOnly(_ products: Target.Dependency...) -> [Target.Dependency] { products }
#else
let appleOnlyDependencies: [Package.Dependency] = []

func appleOnly(_ products: Target.Dependency...) -> [Target.Dependency] { [] }
#endif

let package = Package(
    name: "ExperimentationServiceExamples",
    platforms: [.macOS(.v15), .iOS(.v18), .watchOS(.v11), .visionOS(.v2)],
    dependencies: [
        // Named, so the identity does not depend on the checkout directory's name.
        .package(name: "ExperimentationService", path: ".."),
        // The same requirements as the root manifest's, so both resolve one version of each.
        .package(url: "https://github.com/Kolos65/Mockable", .upToNextMinor(from: "0.6.4")),
        .package(url: "https://github.com/Tyler-Keith-Thompson/Afluent", from: "1.1.63"),
        .package(url: "https://github.com/Tyler-Keith-Thompson/DependencyInjection", from: "1.0.25"),
        .package(url: "https://github.com/pointfreeco/swift-clocks", from: "1.1.1"),
        .package(url: "https://github.com/apple/swift-async-algorithms", from: "1.1.7"),
    ] + appleOnlyDependencies,
    targets: [
        // The screen every example app shows: a flag and an experiment read from a JSONVendor and
        // followed as they change, a circuit breaker, and the debug drawer's plugins over them.
        .target(
            name: "ExampleViews",
            dependencies: [
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "JSONVendorModule", package: "ExperimentationService"),
                .product(name: "FeatureFlagsDebugDrawer", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "AsyncAlgorithms", package: "swift-async-algorithms"),
            ],
            exclude: bazelFiles
        ),
        .testTarget(
            name: "ExampleViewsTests",
            dependencies: [
                "ExampleViews",
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "JSONVendorModule", package: "ExperimentationService"),
                .product(name: "FeatureFlagsDebugDrawer", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "Mockable", package: "mockable"),
            ] + appleOnly(
                .product(name: "DebugDrawer", package: "debugdrawer", condition: .when(platforms: applePlatforms)),
                .product(name: "DebugDrawerFeatureFlagsPlugin", package: "debugdrawer", condition: .when(platforms: applePlatforms)),
                .product(name: "ViewInspector", package: "viewinspector", condition: .when(platforms: applePlatforms))
            )
        ),
        // A vendor over Unleash's Swift SDK: an adapter an app copies, not a module the library ships.
        .target(
            name: "UnleashExample",
            dependencies: [
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
            ] + appleOnly(
                .product(
                    name: "UnleashProxyClientSwift",
                    package: "unleash-proxy-client-swift",
                    condition: .when(platforms: applePlatforms)
                )
            ),
            swiftSettings: [.define("MOCKING", .when(configuration: .debug))]
        ),
        .testTarget(
            name: "UnleashExampleTests",
            dependencies: [
                "UnleashExample",
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
            ] + appleOnly(
                .product(
                    name: "UnleashProxyClientSwift",
                    package: "unleash-proxy-client-swift",
                    condition: .when(platforms: applePlatforms)
                )
            ),
            resources: [.copy("Fixtures")]
        ),
        // A vendor over LaunchDarkly's Swift SDK: an adapter an app copies, not a module the library ships.
        .target(
            name: "LaunchDarklyExample",
            dependencies: [
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
            ] + appleOnly(
                .product(name: "LaunchDarkly", package: "ios-client-sdk", condition: .when(platforms: applePlatforms))
            ),
            swiftSettings: [.define("MOCKING", .when(configuration: .debug))]
        ),
        .testTarget(
            name: "LaunchDarklyExampleTests",
            dependencies: [
                "LaunchDarklyExample",
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
            ] + appleOnly(
                .product(name: "LaunchDarkly", package: "ios-client-sdk", condition: .when(platforms: applePlatforms)),
                // The SDK's stream handler types, which its stream seam hands the tests.
                .product(name: "LDSwiftEventSource", package: "swift-eventsource", condition: .when(platforms: applePlatforms))
            ),
            resources: [.copy("Fixtures")],
            // The tests mock the SDK's own internal seams (its network service and caches), whose
            // Mockable refinements live in the test target, so it generates mocks too.
            swiftSettings: [.define("MOCKING", .when(configuration: .debug))]
        ),
        // A vendor over PostHog's Swift SDK: an adapter an app copies, not a module the library ships.
        .target(
            name: "PostHogExample",
            dependencies: [
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
            ] + appleOnly(
                .product(name: "PostHog", package: "posthog-ios", condition: .when(platforms: applePlatforms))
            ),
            swiftSettings: [.define("MOCKING", .when(configuration: .debug))]
        ),
        .testTarget(
            name: "PostHogExampleTests",
            dependencies: [
                "PostHogExample",
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
            ] + appleOnly(
                .product(name: "PostHog", package: "posthog-ios", condition: .when(platforms: applePlatforms))
            ),
            resources: [.copy("Fixtures")]
        ),
        // A vendor over Statsig's Swift SDK: an adapter an app copies, not a module the library ships.
        .target(
            name: "StatsigExample",
            dependencies: [
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
                .product(name: "Clocks", package: "swift-clocks"),
            ] + appleOnly(
                .product(name: "Statsig", package: "statsig-kit", condition: .when(platforms: applePlatforms))
            ),
            swiftSettings: [.define("MOCKING", .when(configuration: .debug))]
        ),
        .testTarget(
            name: "StatsigExampleTests",
            dependencies: [
                "StatsigExample",
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
                .product(name: "Clocks", package: "swift-clocks"),
            ] + appleOnly(
                .product(name: "Statsig", package: "statsig-kit", condition: .when(platforms: applePlatforms))
            ),
            resources: [.copy("Fixtures")]
        ),
        // A vendor over ConfigCat's Swift SDK: an adapter an app copies, not a module the library ships.
        .target(
            name: "ConfigCatExample",
            dependencies: [
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
                .product(name: "Clocks", package: "swift-clocks"),
            ] + appleOnly(
                .product(name: "ConfigCat", package: "swift-sdk", condition: .when(platforms: applePlatforms))
            ),
            swiftSettings: [.define("MOCKING", .when(configuration: .debug))]
        ),
        .testTarget(
            name: "ConfigCatExampleTests",
            dependencies: [
                "ConfigCatExample",
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
                .product(name: "Clocks", package: "swift-clocks"),
            ] + appleOnly(
                .product(name: "ConfigCat", package: "swift-sdk", condition: .when(platforms: applePlatforms))
            ),
            resources: [.copy("Fixtures")]
        ),
        // A vendor over Split's Swift SDK: an adapter an app copies, not a module the library ships.
        .target(
            name: "SplitExample",
            dependencies: [
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
                .product(name: "Clocks", package: "swift-clocks"),
            ] + appleOnly(
                .product(name: "Split", package: "ios-client", condition: .when(platforms: applePlatforms)),
                .product(name: "NIOCore", package: "swift-nio", condition: .when(platforms: applePlatforms)),
                .product(name: "NIOPosix", package: "swift-nio", condition: .when(platforms: applePlatforms)),
                .product(name: "NIOHTTP1", package: "swift-nio", condition: .when(platforms: applePlatforms))
            ),
            swiftSettings: [.define("MOCKING", .when(configuration: .debug))]
        ),
        .testTarget(
            name: "SplitExampleTests",
            dependencies: [
                "SplitExample",
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "Afluent", package: "afluent"),
                .product(name: "DependencyInjection", package: "dependencyinjection"),
                .product(name: "Mockable", package: "mockable"),
                .product(name: "Clocks", package: "swift-clocks"),
            ] + appleOnly(
                .product(name: "Split", package: "ios-client", condition: .when(platforms: applePlatforms))
            ),
            resources: [.copy("Fixtures")]
        ),
    ]
)
