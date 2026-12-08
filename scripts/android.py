#!/usr/bin/env python3
"""Builds the Android app (Android/) and runs its instrumented tests on an emulator.

    python3 scripts/android.py build              # the debug APK, Android/app/build/outputs/apk
    python3 scripts/android.py test               # its instrumented tests, on an emulator
    python3 scripts/android.py swift <directory>  # the Swift half alone, into a jniLibs directory

The app is a Gradle and Kotlin shell over the library. Its Gradle build runs `swift` before it
packages native libraries: that builds Android/Swift with swift.org's Swift SDK for Android
(`swift build --swift-sdk swift-<version>-RELEASE_android --triple aarch64-unknown-linux-android<api>`,
through swiftly's toolchain of the same version) and copies libExperimentationServiceAndroid.so, the Swift
runtime libraries it loads from the SDK and the NDK's libc++_shared.so into the directory. `test`
runs `connectedDebugAndroidTest` on the one device `adb` lists; with none, it boots the emulator
`--avd` (or <PROJECT>_ANDROID_AVD, the project's name in capitals) without a window and shuts it
down afterwards.

Needs swiftly's toolchain `--swift` (default 6.4.3; `--no-swiftly` builds with the `swift` on the
PATH, which must be that release), its Swift SDK for Android (`swift sdk list`),
the Android SDK (ANDROID_HOME, default ~/Library/Android/sdk), the Android NDK (ANDROID_NDK_HOME,
default the newest under $ANDROID_HOME/ndk) and a JDK for Gradle. docs/agents/android.md says how
to install them and make the emulator. arm64-v8a only: the Apple silicon emulator's ABI and
nearly every phone's. Logs go to .build/android/logs.
"""

import argparse
import os
import pathlib
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
PROJECT = "ExperimentationService"
ANDROID = ROOT / "Android"
SWIFT_PACKAGE = ANDROID / "Swift"
SCRATCH = ROOT / ".build" / "android"
LOGS = SCRATCH / "logs"
LIBRARY = f"lib{PROJECT}Android.so"
# The app's minSdk (Android/app/build.gradle.kts), which the triple names.
API_LEVEL = 28
TRIPLE = f"aarch64-unknown-linux-android{API_LEVEL}"
ABI = "arm64-v8a"
# Libraries every Android device has, which the APK doesn't carry.
SYSTEM_LIBRARIES = {"libc.so", "libm.so", "libdl.so", "liblog.so", "libandroid.so", "libz.so"}


def android_home():
    return pathlib.Path(os.environ.get("ANDROID_HOME", pathlib.Path.home() / "Library" / "Android" / "sdk"))


def android_ndk():
    """The NDK: ANDROID_NDK_HOME, else the newest under $ANDROID_HOME/ndk; exits saying how to install one."""
    if "ANDROID_NDK_HOME" in os.environ:
        return pathlib.Path(os.environ["ANDROID_NDK_HOME"])
    installed = sorted((android_home() / "ndk").glob("*"), key=lambda path: [int(part) for part in path.name.split(".") if part.isdigit()])
    if not installed:
        sys.exit("No Android NDK: set ANDROID_NDK_HOME, or install one with "
                 "`sdkmanager --install 'ndk;<version>'` (docs/agents/android.md).")
    return installed[-1]


def run(command, log, **options):
    """Runs `command` with its output in `log`; returns its exit status."""
    LOGS.mkdir(parents=True, exist_ok=True)
    with open(log, "w") as output:
        return subprocess.run(command, stdout=output, stderr=subprocess.STDOUT, **options).returncode


def needed(library, readelf):
    """The shared libraries `library` names in its dynamic section (DT_NEEDED)."""
    output = subprocess.run([readelf, "--dynamic", str(library)], capture_output=True, text=True, check=True).stdout
    return [line.split("[", 1)[1].split("]", 1)[0] for line in output.splitlines() if "(NEEDED)" in line]


def swift(args):
    """Builds Android/Swift and copies its library and what it loads into `args.directory`."""
    ndk = android_ndk()
    sdk = args.sdk or f"swift-{args.swift}-RELEASE_android"
    environment = {**os.environ, "ANDROID_NDK_HOME": str(ndk)}
    log = LOGS / f"swift-{args.configuration}.log"
    build = ["swift", "build", "-c", args.configuration, "--product", f"{PROJECT}Android",
             "--swift-sdk", sdk, "--triple", TRIPLE, "--scratch-path", str(SCRATCH / "swift"),
             "--package-path", str(SWIFT_PACKAGE)]
    if args.swiftly:
        build = ["swiftly", "run", *build, f"+{args.swift}"]
    if run(build, log, env=environment) != 0:
        print(f"The Swift build failed: see {log.relative_to(ROOT)}", file=sys.stderr)
        return 1
    # Where SwiftPM wrote the library, which differs between its build systems.
    products = pathlib.Path(subprocess.run(build + ["--show-bin-path"], capture_output=True, text=True,
                                           env=environment, check=True).stdout.strip().splitlines()[-1])
    # SwiftPM installs SDKs in either directory, by version.
    runtime = next((folder / f"{sdk}.artifactbundle" / "swift-android" / "swift-resources" / "usr" / "lib" / "swift-aarch64" / "android"
                    for folder in [pathlib.Path.home() / ".swiftpm" / "swift-sdks",
                                   pathlib.Path.home() / "Library" / "org.swift.swiftpm" / "swift-sdks"]
                    if (folder / f"{sdk}.artifactbundle").is_dir()), None)
    if runtime is None:
        print(f"No Swift SDK {sdk} in ~/.swiftpm/swift-sdks or ~/Library/org.swift.swiftpm/swift-sdks", file=sys.stderr)
        return 1
    prebuilt = next((ndk / "toolchains" / "llvm" / "prebuilt").iterdir())
    readelf = prebuilt / "bin" / "llvm-readelf"
    search = [products, runtime, prebuilt / "sysroot" / "usr" / "lib" / "aarch64-linux-android"]
    directory = pathlib.Path(args.directory) / ABI
    if directory.exists():
        shutil.rmtree(directory)
    directory.mkdir(parents=True)
    # Everything the library loads, transitively, that the device lacks.
    pending, copied = [LIBRARY], set()
    while pending:
        name = pending.pop()
        if name in copied or name in SYSTEM_LIBRARIES:
            continue
        found = next((folder / name for folder in search if (folder / name).is_file()), None)
        if found is None:
            print(f"{name}, which the app loads, is in neither the build, the Swift SDK nor the NDK", file=sys.stderr)
            return 1
        shutil.copy2(found, directory / name)
        copied.add(name)
        pending.extend(needed(found, readelf))
    return 0


def gradle(task, log):
    """Runs a Gradle task in Android/ with the Android SDK the script found."""
    # The NDK too, which strips the native libraries the APK packages.
    environment = {**os.environ, "ANDROID_HOME": str(android_home()), "ANDROID_NDK_HOME": str(android_ndk())}
    status = run([str(ANDROID / "gradlew"), "--project-dir", str(ANDROID), task], log, env=environment)
    if status != 0:
        print(f"gradle {task} failed: see {log.relative_to(ROOT)}", file=sys.stderr)
    return status


def build(args):
    status = gradle("assembleDebug", LOGS / "build.log")
    if status == 0:
        print(f"Built {(ANDROID / 'app' / 'build' / 'outputs' / 'apk' / 'debug' / 'app-debug.apk').relative_to(ROOT)}")
    return status


def devices(adb):
    output = subprocess.run([adb, "devices"], capture_output=True, text=True, check=True).stdout
    return [line.split()[0] for line in output.splitlines()[1:] if line.endswith("\tdevice")]


def boot(avd, adb):
    """Starts the emulator `avd` without a window and waits for it to boot; returns its process."""
    emulator = android_home() / "emulator" / "emulator"
    listed = subprocess.run([str(emulator), "-list-avds"], capture_output=True, text=True).stdout.split()
    if avd not in listed:
        sys.exit(f"No device on adb and no emulator {avd!r} (emulator -list-avds: {', '.join(listed) or 'none'}). "
                 "Make one as docs/agents/android.md says, or pass --avd.")
    LOGS.mkdir(parents=True, exist_ok=True)
    process = subprocess.Popen([str(emulator), "-avd", avd, "-no-window", "-no-audio", "-no-snapshot-save", "-no-boot-anim"],
                               stdout=open(LOGS / "emulator.log", "w"), stderr=subprocess.STDOUT)
    deadline = time.monotonic() + 600
    while time.monotonic() < deadline:
        if process.poll() is not None:
            sys.exit(f"The emulator {avd} exited ({process.returncode}): see .build/android/logs/emulator.log")
        booted = subprocess.run([adb, "shell", "getprop", "sys.boot_completed"], capture_output=True, text=True).stdout.strip()
        if booted == "1":
            return process
        time.sleep(2)
    process.terminate()
    sys.exit(f"The emulator {avd} didn't boot in 10 minutes: see .build/android/logs/emulator.log")


def test(args):
    adb = str(android_home() / "platform-tools" / "adb")
    attached = devices(adb)
    if len(attached) > 1:
        sys.exit(f"adb lists {len(attached)} devices ({', '.join(attached)}); set ANDROID_SERIAL to the one to test on")
    emulator = None if attached else boot(args.avd, adb)
    try:
        status = gradle("connectedDebugAndroidTest", LOGS / "test.log")
    finally:
        if emulator is not None:
            subprocess.run([adb, "emu", "kill"], capture_output=True)
            emulator.wait(timeout=120)
    report = "Android/app/build/reports/androidTests/connected/debug/index.html"
    print(f"Instrumented tests {'passed' if status == 0 else 'FAILED'}: see {report}")
    return status


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("build", help="the debug APK").set_defaults(run=build)
    tests = commands.add_parser("test", help="the instrumented tests, on an emulator")
    tests.add_argument("--avd", default=os.environ.get(f"{PROJECT.upper()}_ANDROID_AVD", PROJECT.lower()))
    tests.set_defaults(run=test)
    native = commands.add_parser("swift", help="the Swift half, into a jniLibs directory (Gradle runs it)")
    native.add_argument("directory")
    native.add_argument("-c", "--configuration", default="release", choices=["debug", "release"])
    native.add_argument("--swift", default="6.4.3")
    native.add_argument("--sdk", default=None, help="default: swift-<swift>-RELEASE_android")
    native.add_argument("--no-swiftly", dest="swiftly", action="store_false",
                        help="build with the swift on the PATH, which must be --swift's release")
    native.set_defaults(run=swift)
    args = parser.parse_args()
    return args.run(args)


if __name__ == "__main__":
    sys.exit(main())
