// swift-tools-version: 6.4
import PackageDescription

// The Swift half of the Android app: the library, built with the Swift SDK for Android into
// libExperimentationServiceAndroid.so, which the app loads and calls through JNI. In its own package so the
// published library never depends on it; it depends on the library by path. Hand-written, unlike
// the root manifest: scripts/modules.py doesn't generate it. The app's Gradle build builds it
// through scripts/android.py; see docs/agents/android.md.
let package = Package(
    name: "ExperimentationServiceAndroid",
    products: [
        .library(name: "ExperimentationServiceAndroid", type: .dynamic, targets: ["ExperimentationServiceAndroid"]),
    ],
    dependencies: [
        // Named, so the identity does not depend on the checkout directory's name.
        .package(name: "ExperimentationService", path: "../.."),
    ],
    targets: [
        // JNI's types come from the SDK's `jni` module (the NDK's jni.h). OFREPVendorModule is
        // here so CI's Android build (Android.yml) compiles it, though the app reads its flag
        // through a JSONVendor alone.
        .target(
            name: "ExperimentationServiceAndroid",
            dependencies: [
                .product(name: "FeatureFlags", package: "ExperimentationService"),
                .product(name: "JSONVendorModule", package: "ExperimentationService"),
                .product(name: "OFREPVendorModule", package: "ExperimentationService"),
            ]
        ),
    ]
)
