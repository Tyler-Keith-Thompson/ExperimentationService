import java.util.Properties

plugins {
    id("com.android.application")
}

// The Swift half (Android/Swift): libExperimentationServiceAndroid.so and the Swift runtime it loads, which
// scripts/android.py builds with the Swift SDK for Android before every build. SwiftPM decides what
// to rebuild, so Gradle always runs it.
val swiftLibraries = layout.buildDirectory.dir("swift/jniLibs")
val buildSwift = tasks.register<Exec>("buildSwift") {
    description = "Builds Android/Swift with the Swift SDK for Android into build/swift/jniLibs."
    commandLine("python3", rootProject.file("../scripts/android.py").path, "swift", swiftLibraries.get().asFile.path)
    outputs.dir(swiftLibraries)
    outputs.upToDateWhen { false }
}
tasks.named("preBuild") { dependsOn(buildSwift) }

android {
    namespace = "com.example.experimentationservice"
    compileSdk = 35
    // The NDK scripts/android.py builds the Swift half with, which strips its libraries. AGP wants
    // its version beside its path.
    System.getenv("ANDROID_NDK_HOME")?.let { home ->
        ndkPath = home
        ndkVersion = Properties()
            .apply { file("$home/source.properties").inputStream().use { load(it) } }
            .getProperty("Pkg.Revision")
    }

    defaultConfig {
        applicationId = "com.example.experimentationservice"
        // The API level scripts/android.py builds the Swift half for (API_LEVEL there).
        minSdk = 28
        targetSdk = 35
        versionCode = 1
        versionName = "1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // The one ABI the Swift half is built for: Apple silicon's emulator and nearly every phone.
        ndk { abiFilters += "arm64-v8a" }
    }

    sourceSets {
        getByName("main") { jniLibs.directories.add(swiftLibraries.get().asFile.path) }
    }
}

dependencies {
    androidTestImplementation("androidx.test:runner:1.7.0")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test:core:1.7.0")
}
