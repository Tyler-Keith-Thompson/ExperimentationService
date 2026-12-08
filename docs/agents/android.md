# The Android app

`Android/` is a Gradle project with one module, `app`: a Kotlin activity and its instrumented
tests. The library reaches it through `Android/Swift`, a SwiftPM package whose dynamic library
(`libExperimentationServiceAndroid.so`) exports Swift functions to Kotlin through JNI. Before every build, the
`buildSwift` task in `Android/app/build.gradle.kts` runs `scripts/android.py swift`. That builds
the package with the Swift SDK for Android for `arm64-v8a`, then copies the library and everything
it loads (the Swift runtime from the SDK, the NDK's `libc++_shared.so`) into
`app/build/swift/jniLibs`, which the APK packages.

| Command | Does |
|---|---|
| `just android` | The debug APK, `Android/app/build/outputs/apk/debug/app-debug.apk` |
| `just android-test [--avd X]` | The instrumented tests on the one device `adb` lists; with none, on the emulator `X` (default the project's name in lowercase), booted without a window and shut down afterwards |

Logs go to `.build/android/logs`, and the test report to
`Android/app/build/reports/androidTests/connected/debug/index.html`. Neither recipe runs under
`just test`, and no CI job runs them.
CI's Android job (`.github/workflows/Android.yml`) builds the Swift half alone, on Linux with the
SDK, the NDK below (r28c) and `scripts/android.py swift --no-swiftly`: a module that stops compiling for
Android fails it. Its pins (the SDK's URL and checksum, the NDK's version and checksum) change with
the Swift release.

## Installing what it needs (once per Mac)

1. The Swift toolchain the SDK matches: `swiftly install 6.4.3`.
2. The Swift SDK for Android of that version. swift.org's "Getting Started with the Swift SDK for
   Android" gives the `swift sdk install` command with its URL and checksum. `swift sdk list` then
   shows `swift-6.4.3-RELEASE_android`.
3. Android's command-line tools: Android Studio, or `brew install --cask android-commandlinetools`.
   Then, with `ANDROID_HOME` set (default `~/Library/Android/sdk`):

   ```sh
   sdkmanager --install "platform-tools" "emulator" "platforms;android-35" \
       "system-images;android-35;default;arm64-v8a" "ndk;28.2.13676358"
   ```

   Gradle installs the build tools it needs on the first build, once the licenses are accepted
   (`sdkmanager --licenses`).
4. Link the NDK into the Swift SDK: run its `setup-android-sdk.sh` with `ANDROID_NDK_HOME` set to
   the NDK (`$ANDROID_HOME/ndk/<version>`). It is in the SDK's bundle, under
   `~/.swiftpm/swift-sdks/swift-6.4.3-RELEASE_android.artifactbundle/swift-android/scripts/`, or
   the same path under `~/Library/org.swift.swiftpm/swift-sdks`.
5. The emulator, named after the project in lowercase so `just android-test` finds it:

   ```sh
   avdmanager create avd --name experimentationservice --package "system-images;android-35;default;arm64-v8a"
   ```

6. A JDK of version 17 or later for Gradle (`java -version`). The Gradle wrapper (`Android/gradlew`)
   downloads Gradle itself, checked against the checksum in `gradle/wrapper/gradle-wrapper.properties`.

`scripts/android.py` takes the NDK from `ANDROID_NDK_HOME`, else the newest under
`$ANDROID_HOME/ndk`. `--swift` and `--sdk` on `scripts/android.py swift` pick another toolchain and
SDK; keep them in step.

## Changing it

- **A function the app calls**: a `@_cdecl("Java_com_example_experimentationservice_<Class>_<method>")`
  function in `Android/Swift/Sources/ExperimentationServiceAndroid`, taking the `JNIEnv` pointer, the class (or
  the object for an instance method) and the arguments as JNI types. Declare it `external` in the
  Kotlin class of that name, with `@JvmStatic` on an `object`. Swift errors become Java exceptions
  (`ThrowNew`), never traps. Add an instrumented test of each result and each exception.
- **Another library module**: add its product to the `ExperimentationServiceAndroid` target's dependencies in
  `Android/Swift/Package.swift`.
- **A module that can't build for Android** (one on a package without Android support): list it in
  `NON_ANDROID_TARGETS` (`scripts/modules.py`), with every module and executable that depends on
  it, then `just modules`. On Android the umbrella then neither depends on it (`.when(platforms:)`)
  nor imports it (`#if !os(Android)`). Its product stays in the manifest, which can't tell an
  Android build from the host's, so keep it out of `Android/Swift/Package.swift`.
- **The minimum Android version**: `minSdk` in `Android/app/build.gradle.kts` and `API_LEVEL` in
  `scripts/android.py`, together. The triple the Swift half builds for names it.
- **Another ABI** (`x86_64` for an Intel Mac's emulator): `ABI` and `TRIPLE` in
  `scripts/android.py` build one ABI; building several means one Swift build per triple, and
  `abiFilters` in `build.gradle.kts` listing each.
- **The package name** `com.example.experimentationservice` is `namespace` and `applicationId` in
  `build.gradle.kts`, the Kotlin sources' `package` and directories, and the `@_cdecl` names in
  `Android/Swift/Sources/ExperimentationServiceAndroid`. Change them together before publishing to a store. A
  JNI function the library itself ships keeps its own name, since it names the library's Java class.
