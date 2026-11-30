// swift-tools-version: 6.4
import PackageDescription

// The example apps, in their own package so the published library never depends on what they use.
// It depends on the library by path. Hand-written, unlike the root manifest: scripts/modules.py
// doesn't generate it. `just examples-test` tests it; see Examples/README.md.

// Bazel's files sit beside the sources the Apple apps build (Examples/Apps/ExampleApp).
let bazelFiles = ["BUILD.bazel"]

let applePlatforms: [Platform] = [.macOS, .macCatalyst, .iOS, .tvOS, .watchOS, .visionOS]

// Unleash's SDK builds for Apple platforms alone: it uses URLSession without FoundationNetworking
// and Combine's ObservableObject. So it's declared on an Apple host alone, as the root manifest
// does its Apple-only packages, and UnleashExample's sources and tests sit under
// `#if canImport(UnleashProxyClientSwift)`, which leaves them empty on Linux.
#if canImport(Darwin)
let appleOnlyDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/Unleash/unleash-proxy-client-swift", from: "2.5.2"),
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
        .package(url: "https://github.com/Tyler-Keith-Thompson/Afluent", from: "1.1.55"),
        .package(url: "https://github.com/Tyler-Keith-Thompson/DependencyInjection", from: "1.0.25"),
    ] + appleOnlyDependencies,
    targets: [
        .target(
            name: "ExampleViews",
            dependencies: [.product(name: "FeatureFlags", package: "ExperimentationService")],
            exclude: bazelFiles
        ),
        .testTarget(
            name: "ExampleViewsTests",
            dependencies: ["ExampleViews", .product(name: "FeatureFlags", package: "ExperimentationService")]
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
    ]
)
