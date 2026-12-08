# ExperimentationService: notes for coding agents

ExperimentationService is a vendor-agnostic Swift library for feature flags, A/B tests and experiments, for apps and services on every platform Swift runs on. App code asks one API for a flag's value and listens to changes reactively through Afluent, whichever vendor (or several) answers behind it. Its concepts: a FeatureFlag that can lock in its value so a feature keeps the value it started with, a CircuitBreaker that exists only to shut off a misbehaving thing, overrides layered over vendor values, a DebugDrawer plugin built on all of these, and many vendor adapters, none of them required. It optimizes for a small, typed, testable core that no single vendor shapes. Swift 6.4 (minimum).
Bazel is the development build; SwiftPM is the published package. `README.md` is the user-facing
overview.

This file came from a project template. Sections marked *default* describe how the owner likes
every project built; delete a rule only when it cannot apply here, and say so in the commit.

## Layout

```
Sources/<Module>/                One directory per module, each with a generated BUILD.bazel
Sources/ExperimentationService/             Umbrella module (@_exported imports) and the landing DocC catalog
Plugins/<Plugin>/                SwiftPM command plugins (PLUGINS in scripts/modules.py); Bazel builds none
Tests/<Module>Tests/             One test target per module; Performance/ holds speed-reliant tests
tools/test_host/                 The empty app every simulator test runs inside, so windows get a scene, and their runner
tools/ui_test/                   The runner every UI test (`ios_ui_test`) takes, or its pre-action for one's own: it uninstalls the app first
tools/watchos/                   The watchOS simulator tests' runner (WATCH_SIMULATOR_TESTS) and the hosted ones' app
tools/tvos/                      The tvOS simulator tests' runner (TVOS_SIMULATOR_TESTS) and the hosted ones' app
tools/visionos/                  The visionOS simulator tests' runner (VISIONOS_SIMULATOR_TESTS) and the hosted ones' app
tools/apple_simulator/           The runner rule those take, the host apps' code, and the rule that builds the tests for devices
tools/docc_platforms/            The DocC rules' test: a UIKit-only type reaches an archive through its iOS symbol graph
Sources/FeatureFlags/            FeatureFlag, Vendor, StaticVendor and FlagClient: the vendor-neutral core
tools/lint.bzl                   `just lint`: SwiftLint (.swiftlint.yml) and a11y-check over first-party targets
Tests/ExperimentationServiceTests/          The README examples, verbatim
Tests/ExperimentationServiceTestSupport/    Shared test fixtures (data only)
scripts/modules.py               The module graph
scripts/mutants/<Module>.py      Planted bugs for `just mutate <Module>` (scripts/mutate.py)
Examples/                        The example apps, a SwiftPM package of their own; Apps/ExampleApp the Apple apps Bazel builds
Android/                         The Android app: a Gradle and Kotlin shell; Swift/ the library's JNI side, a SwiftPM package
tools/                           Bazel rule wrappers (warnings as errors, Swift 6 mode), DocC rules;
                                 tools/bazel (BuildBuddy, sweeping stale output bases)
docs/agents/                     How-tos for one kind of change each, linked from below
.github/workflows/Windows.yml    SwiftPM's tests on Windows, a job CI calls; `just windows` runs it alone
.github/workflows/WASI.yml       SwiftPM's tests on wasm32-wasi, a job CI calls; `just wasi-test` runs them locally
```

`Benchmarks/` is a separate SwiftPM package (ordo-one/benchmark), generated from `BENCHMARKS` in
`scripts/modules.py`. Bazel builds none of it; `Benchmarks/BUILD.bazel` only caches each target's
simulated counts (`tools/benchmarks.bzl`). See `Benchmarks/README.md`.
`Examples/` is a separate SwiftPM package of example apps that depends on the library by path, so
the published package never depends on what the examples use. Its `Package.swift` and its few
`BUILD.bazel` files are hand-written, not generated: SwiftPM builds and tests it
(`just examples-test`), and Bazel builds only the Apple apps (`Examples/Apps/ExampleApp`: iPhone and
iPad, Mac, visionOS, watchOS), every target `manual`, so `just test` never builds them, on a Mac
or on Linux. The root BUILD.bazel lists them in `APP_TARGETS`, so `just generate` gives each an
Xcode scheme. rules_apple has no Mac Catalyst rule: the Mac app stands in for it, and a
Catalyst build would have to come from SwiftPM (`--triple arm64-apple-ios18.0-macabi`) outside
Bazel. See `Examples/README.md`.
`Android/` is the Android app, which Bazel ignores. `Android/Swift` is a hand-written SwiftPM
package that depends on the library by path and exports it to Kotlin through JNI (`@_cdecl`
functions named `Java_<package>_<class>_<method>`). The app's Gradle build has
`scripts/android.py swift` build that package with the Swift SDK for Android and copy the library,
the Swift runtime it loads and the NDK's libc++_shared.so into the APK. `just android` builds the
APK; `just android-test` runs the instrumented tests (`Android/app/src/androidTest`) on an
emulator. Neither runs under `just test`. `docs/agents/android.md` says how to install the SDKs and
make the emulator.
CI builds the Swift half alone (`.github/workflows/Android.yml`), on every branch but main; no
emulator runs there, so the instrumented tests stay local.
Windows builds and tests the package with SwiftPM alone, in `.github/workflows/Windows.yml`, a job
CI runs on every branch but main and Release runs before it releases. Bazel never builds for
Windows, since rules_swift's Windows support doesn't cover what the Bazel graph uses (the DocC
rules, the mocks' build settings, the test runners), so `just test` checks nothing under
`#if os(Windows)`. `just windows` runs the job on the committed HEAD from a Mac or Linux and waits
for it. `NON_WINDOWS_PACKAGES` and `NON_WINDOWS_TARGETS` (`scripts/modules.py`) leave out what
can't build there. `docs/agents/windows.md` has the rest.

### Module graph

`scripts/modules.py` is the source of truth for modules, their dependencies, test targets,
external packages and platforms. `just modules` regenerates `Package.swift`, every `BUILD.bazel`,
the umbrella module and `swift/Package.swift` from it. Never edit the generated files by hand;
`//:package_swift_test` fails when `Package.swift` disagrees with the Bazel graph.
`just modules` refuses a table or function defined twice, as a template update can leave one:
keep the definition holding the project's rows.

- A module name takes a `Module` suffix only when it would otherwise equal its main type's name
  (`GreetingModule` would hold `Greeting`). No catch-all modules ("Core", "Utilities").

Before a change to the graph, read its how-to in `docs/agents/`:

- `module-graph.md`: modules, test targets, executables, external packages and mocks.
- `resources.md`: a module's resources, a test target's fixtures.
- `generated-sources.md`: Swift sources generated at build time.
- `macros.md`: macros and their compiler plugins, which a compile-failure fixture loads from its deps.
- `plugins.md`: SwiftPM command plugins.
- `swift-version.md`: raising the Swift floor.

## Commands

Every shell command gets a timeout. macOS has no `timeout`; use
`perl -e 'alarm 1800; exec @ARGV' <command>`.

| Command | Does |
|---|---|
| `just build` / `just test` | Build / test everything (debug) |
| `bazel test //Tests/XTests` | One test target (`just test-one //Tests/XTests`) |
| `just filter <pattern>` | Tests whose name matches |
| `<VARIABLE>=… just live-test [bazel flags]` | The live tests (`LIVE_TESTS`), which reach real services with a credential from the environment; `just test` never runs them |
| `just mutate <Module> [--all]` | Mutation testing through Bazel: every planted bug in `scripts/mutants/<Module>.py` must be caught; caught ones stay cached, pinned to their tests in `<Module>.pins.json` |
| `just wasi-test [-c release] [--targets X,Y \| --executables [A,B]]` | SwiftPM tests on wasm32-wasi under wasmtime: a 32-bit `Int`; `--executables` runs `WASI_EXECUTABLES` alone |
| `just examples-test`, `just example-ios` / `-mac` / `-visionos` / `-watchos`, `just examples` | The examples' tests (SwiftPM, in `Examples/`); build one Apple example app; every app, then the tests |
| `just android`, `just android-test [--avd X]` | The Android app's debug APK; its instrumented tests on the one device `adb` lists, else on an emulator booted without a window |
| `just windows` | The Windows CI job on the committed HEAD, through a `windows-check/` branch it deletes afterwards; its log when it fails |
| `just test-release` | `--config=release`: builds and runs only the `XPerformanceTests` targets |
| `just spm-test`, `just verify` | SwiftPM tests; both build systems |
| `just modules` | Regenerate build files from `scripts/modules.py` |
| `just sources` | Rewrite the checked-in copies of generated sources (`GENERATED_SOURCES`) that SwiftPM compiles |
| `just resolve` | Re-resolve Bazel's SwiftPM dependencies after editing `PACKAGES` |
| `just bench [--target X]` | Benchmarks; `just bench-compare` against the `main` baseline |
| `just bench-simulated-compare [--target X]` | Simulated counts (Callgrind in a Linux VM, from `~/workspace/BenchmarkHarness`) against the committed `simulated` baseline; `just bench-simulated [--target X]` re-records it. Both measure only targets whose code changed |
| `just docs` | Combined DocC site into `.build/docs` |
| `just generate` | Xcode project from the Bazel graph, in `xcode/` |
| `just buildbuddy-key`, `just ci-secrets` | Store the BuildBuddy key in the Keychain (once per Mac; builds then use the remote cache); set it as this repository's Actions secret with `gh` |
| `just template-update` | Merge the project template's changes since `.template.json`'s commit; resolve conflicts, then `just modules`, `just test` |
| `just lint` | SwiftLint and a11y-check over every first-party target; `just test` runs it first |
| `just record-snapshots` | Re-record every snapshot reference (through SwiftPM) after a change to how a view looks |
| `bazel query 'rdeps(//Tests/..., //Sources/X)'` | Test targets affected by a change to X |

- Debug is the default configuration. Every test target except the `XPerformanceTests` ones is
  tagged `debug-only`, which `--config=release` filters out.
- A test that bounds wall-clock time, or runs a large input under `.timeLimit`, belongs in
  `Tests/X/Performance/`.
- Release builds use their own output base (see the justfile). Don't create other output bases
  or copies of the repo, and shut down any extra Bazel server you start.
- `tools/load-gate` (a Claude Code hook) holds a command that builds or tests while the machine
  is busy, and says how long it waited. `LOAD_GATE=off` turns it off; its docstring has the rest.
- Run suites through Bazel, not `swift test --filter`.
- First-party warnings are errors (`tools/swift_rules.bzl`); dependencies build quietly. Fix the
  warning, never suppress it. DocC's are too: `just docs` fails on a link that doesn't resolve.
- On a Mac, each module's DocC archive also takes its symbol graph for every platform in
  `DOCS_PLATFORMS` (`scripts/modules.py`), built for that platform's devices, so code under
  `#if canImport(UIKit)` or `#if os(watchOS)` gets a page and links to it resolve. Linux documents
  the host's API alone.
  That's why the DocC workflow runs on macOS.
- CI's Bazel jobs run in the project template's `swift-bazel` image: a new `.bazelversion` or
  Swift needs a new tag of it (`docs/agents/swift-version.md`).
- Exit tests (`#expect(processExitsWith:)`) go in files of their own, apart from the other tests:
  builds for platforms that cannot start a child process leave those files out.
- A test target in `WATCH_SIMULATOR_TESTS`, `TVOS_SIMULATOR_TESTS` or `VISIONOS_SIMULATOR_TESTS`
  (`scripts/modules.py`) runs in that simulator (`<Target>WatchSimulator`, `TVSimulator`,
  `VisionSimulator`) and is built and linked for its devices (`<Target>WatchDevice`, ...), under
  `just test` on a Mac with the runtime of Xcode's SDK for it installed; Linux skips both. Its exit
  tests sit under `#if !os(iOS) && !os(watchOS) && !os(tvOS) && !os(visionOS)`. A test of code
  that needs a running app or a scene, or of views ViewInspector hosts, goes in
  `HOSTED_SIMULATOR_TESTS` too, and runs inside `tools/<platform>:test_host`.
  `docs/agents/module-graph.md` has the rest.

### 32-bit `Int` (WebAssembly)

watchOS's arm64_32 and wasm32 have a 32-bit `Int`; `just wasi-test` runs the suites there. Before
changing what runs on WASI, or when a test fails only there, read `docs/agents/wasm.md`: how the
script builds and runs, and what WASI can't do (exit tests, threads, time limits, resource lookups
in subdirectories, packages on NIOPosix). An executable runs there through `WASI_EXECUTABLES`
(`scripts/modules.py`), which compares its output and exit status. A module that can't build for
WASI goes in `NON_WASI_TARGETS`, with its tests and dependents, rather than behind `#if` in every file.
CI runs the same script in `.github/workflows/WASI.yml`.

## Views

Some modules hold SwiftUI views: `FeatureFlagsDebugDrawer` is the first, with DebugDrawer's
Feature Flags plugin over a `FlagClient` and a Circuit Breakers plugin of its own. The examples
below name the template's `GreetingCard` for the shape a view takes. View modules are ordinary
library modules: in `MODULES` and Package.swift, and in the umbrella module when the package has
one, built for macOS by Bazel and for every platform by SwiftPM.

- **Linux builds them empty.** SwiftUI is on Apple platforms alone, and CI builds on Linux, as can
  anyone who depends on the package, so a view module's sources sit under
  `#if canImport(SwiftUI)` and its tests under `#if os(macOS)`. The view-test packages
  (ViewInspector, SnapshotTesting, IssueReporting) are in `APPLE_ONLY_PACKAGES`, so Package.swift
  declares them on an Apple host alone and Linux builds none of them, and a test target of views alone is in `APPLE_ONLY_TESTS`, so Bazel skips it off
  macOS rather than fail a run of no tests.
  The DocC workflow runs on macOS, so the published site documents the views; the rest of CI
  stays on Linux.
- **A view is a function of its input.** It takes values (`GreetingCard(greeting:)`), keeps what
  it changes itself in `@State`, and holds no services: a view that needs one takes a closure or a
  value from the caller. When a screen can show several things, its state is one enum with a case
  per thing (Seams and composition). A module that grows a seam (network, disk, clock) puts it behind
  a protocol as that section says, in a module of its own below the views.
- **View tests** use ViewInspector on the Mac: host the view (`ViewHosting.host`), act through
  `sut.inspection.inspect` (`tap`, `setInput`), then inspect what it shows. They run `@MainActor`
  and `.serialized`, without `withMainSerialExecutor`: `swift test` runs them too, in one process
  with every other target (Tests, Deterministic concurrency). The view's `let inspection = Inspection<Self>()` and its `.onReceive` are the
  one hook production code carries for tests; the test target makes `Inspection` an
  `InspectionEmissary`. To run them in the simulators as well, guard them with
  `#if canImport(ViewInspector)` and list the target in `SIMULATOR_TESTS` for iOS, and for watchOS,
  tvOS and visionOS in their tables and `HOSTED_SIMULATOR_TESTS` (`docs/agents/module-graph.md`).
  The snapshot tests stay the Mac's, and the simulator builds leave SnapshotTesting out. A
  presentation macOS lacks (a full-screen cover) is tested under `#if !os(macOS)`.
- **Snapshot tests** pin how each state renders, in light and dark: `ImageRenderer` draws the view
  in the color scheme the test sets, and `assertSnapshot` compares it with the reference in
  `__Snapshots__` beside the test (Bazel puts them in the test's runfiles). macOS doesn't scale
  text with Dynamic Type, so the Mac pins no Dynamic Type sizes. `ImageRenderer` draws SwiftUI's
  own views; one that wraps AppKit (`NSViewRepresentable`) renders as a placeholder, so host that
  one in an `NSWindow` and snapshot the `NSHostingView`. A snapshot is worth only what a person
  reads in it, so look at every recorded image before committing it. After a change to how a view
  looks, `just record-snapshots`, then review the changed images in `git diff`.
- **Accessibility**: every control has an `accessibilityLabel`; an image that only decorates is
  `accessibilityHidden(true)`; rows that read as one item combine (`.accessibilityElement(children:
  .combine)`); animations respect `accessibilityReduceMotion`; sizes that should grow with text use
  `@ScaledMetric`, and fonts are text styles (`.title`), never fixed sizes. `just lint` runs
  a11y-check over the views.
- `just lint` (SwiftLint, `--strict`, `.swiftlint.yml` plus `.swiftlint-tests.yml` for tests) must
  pass; fix the code rather than disable a rule inline.

## Building blocks

The owner's own libraries come first under "Don't reinvent the wheel" (House rules), before
hand-written code or a third-party package for the same job. Each session starts with the list of
them, found on GitHub by a SessionStart hook (`scripts/building_blocks.py`), with each one's
products and status; check it before writing anything general (a data structure, a client, a state
store, an analytics or flag layer). `docs/agents/building-blocks.md` says how a library is found and
how to depend on one.
Every project leans on DependencyInjection and Afluent (Seams and composition) and SwiftPRNG (seeded
tests).
DebugDrawer holds an app's debug-only tools, as plugins.

Their conventions carry over: value types, typed errors, tests with Swift Testing.

## Workflow

### Adding a feature

A feature is done when it has all of these. Copy what its sibling features in the module already
have.

1. **Code and docs.** The implementation, with doc comments per "Docs" below. A new module gets a
   row in `scripts/modules.py`, then `just modules`, the README's module table and the umbrella
   DocC catalog's topic list (``` ``/Module`` ```: a link to another module needs the slash).
2. **Tests** in `Tests/<Module>Tests`:
   - hand-worked cases;
   - edge cases: empty input, one element, the boundaries of every range;
   - every error the code throws, each from the input that causes it;
   - a property test against a naive reference (`swift-property-based`).
   - planted bugs in `scripts/mutants/<Module>.py` for the new code, then `just mutate <Module>`:
     every mutant caught, or a note in the spec on why a survivor is equivalent. A new module
     gets a spec of its own, copied from `FeatureFlags.py`. Each mutant is a Bazel test that runs
     the spec's `TESTS`, simulator targets included, so a mutant in code under
     `#if canImport(UIKit)` is caught there. Commit `scripts/mutants/<Module>.pins.json`, the
     tests that caught each mutant: a later run reruns a mutant only when what its tests are
     built from changed, and then only those tests.
3. **A README example**, if the feature changes how the package is introduced, copied verbatim
   into `Tests/ExperimentationServiceTests`.
4. **A benchmark** in `Benchmarks/Benchmarks/<Module>Benchmarks` (a row in `BENCHMARKS`, then
   `just modules`) where speed matters, starting with a `BASELINE` entry: the hand-written form the code must keep pace with. Measure in
   release, and add a ratio test in `Tests/<Module>Tests/Performance/` where siblings have one.
   Use small inputs in debug builds, because the timing only runs in release.
   Judge a speed change by `just bench-simulated-compare --target <Module>Benchmarks`, and
   re-record the `simulated` baseline it touches (`docs/agents/benchmarks.md`).

Watch for these:

- A closure inside `#expect` nested in another closure can run the wrong body, or crash the
  Linux compiler. Put the body in a nested `func`.
- Hoist literals to typed `let`s rather than writing them inline in `#expect`.
- Iterate dictionary keys sorted wherever order is visible.

### What to run

| Change | Run |
|---|---|
| Any library code | `bazel test` for every target in `bazel query 'rdeps(//Tests/..., //Sources/X)'` but the live tests (`LIVE_TESTS`), then `just test-release`; `just live-test` when a live test's code changed |
| `scripts/modules.py` | `just modules`, `just test` (which runs `//:package_swift_test`), `just spm` |
| A view module, or anything a view draws with | `just test` (lint, view and snapshot tests); `just record-snapshots` if it should look different, then review the images; `just spm-test` |
| Integer arithmetic that could overflow, or anything platform-conditional | `just wasi-test -c release --targets XTests` (a 32-bit `Int`) |
| Code under `#if os(watchOS)`, `os(tvOS)` or `os(visionOS)`, or `tools/apple_simulator` | `bazel test` the target's `<Target><Stem>Simulator` and `<Target><Stem>Device` (`WATCH_SIMULATOR_TESTS`, `TVOS_SIMULATOR_TESTS`, `VISIONOS_SIMULATOR_TESTS`) |
| Public API under `#if` for a platform, `DOCS_PLATFORMS`, or `tools/docc.bzl` | `just docs` on a Mac, which builds every platform's symbol graph |
| `Benchmarks/`, or an API the benchmarks call | `cd Benchmarks && env -u TOOLCHAINS xcrun --toolchain default swift build -c release` |
| `Examples/`, or an API the examples call | `just examples-test`, then each `just example-*` the change touches (`just examples` for all) |
| `Android/`, `scripts/android.py`, or an API the app calls | `just android-test` (needs the Android SDK and an emulator; say so when they aren't installed) |
| Code under `#if os(Windows)`, `NON_WINDOWS_PACKAGES`, `NON_WINDOWS_TARGETS` or `.github/workflows/Windows.yml` | `just windows`, after committing |
| A change meant to be faster | `just bench-simulated-compare --target <Module>Benchmarks`, not `just bench-compare` |

### Pushing

Push finished work to `main` yourself; don't wait to be asked, and never end a task with
finished commits unpushed. Every push to `main` releases a patch version, and CI minutes are
scarce, so push once per batch rather than once per commit: when the work the owner gave you is
done (the whole request, or Ready is empty when working the backlog), push everything it
produced together.

1. Verify the committed state in a clean worktree: `bazel test //...` in debug, then
   `--config=release`.
2. Push, then watch the Release and DocC workflows to green, and fix anything that breaks.
3. Don't add CI steps that rebuild without the owner's approval.

## House rules

### Code (*default*)

- **Declarative and composable.** Describe what a value is, not the steps that build it. Prefer
  small types and functions that compose (modifiers returning a new value, result builders,
  protocol extensions) over flags, configuration objects and long imperative bodies. A caller
  should be able to read an expression top to bottom and know the result.
- **Don't reinvent the wheel.** If the Swift ecosystem already has it, use it. Before writing a
  data structure, algorithm, parser, concurrency primitive or test tool, look in this order:
  1. The owner's libraries (Building blocks above).
  2. Apple: the standard library and Foundation, then Apple's open-source packages
     (swift-collections, swift-algorithms, swift-async-algorithms, swift-log, swift-nio, …), then
     the platform frameworks where every target, Linux CI included, has them.
  3. Well-maintained community packages (Mockable and swift-property-based are already the
     picks for mocks and property tests).

  Write it yourself only when nothing fits: the package can't support the platforms, can't meet
  a measured performance need, or would pull in far more than the job needs. Say which package
  was rejected and why in the commit message.
- Public types are value types. Mutation returns a new value or is a clearly named `mutating`
  method; no shared mutable state reached through globals.
- Use the standard library's `Atomic`/`Mutex` or swift-atomics for shared state. No hand-rolled
  atomics.
- Names come from established libraries or the literature, familiar programmer terms first.
  Never invent names. No synonym typealiases; one name per concept. Spell names out.
- Delete unused API rather than keeping it.
- Small files, one main type each. Vocabulary a body needs goes in a `fileprivate` extension on
  the type it describes (`extension User { fileprivate func matches(_ term: String) -> Bool }`),
  so the body reads as a sentence.
- No hooks or SPI added only for tests.
- Underscored Swift features (`@_spi`, `_modify`, `@_effects`, `@_exported`) are fine where they
  help. Apple private API is not (undocumented symbols, private selectors or frameworks, anything
  App Review rejects).

### Seams and composition (*default*)

How code that reaches past the process is split: networks, disks, clocks, other services. A pure
library with none of that can skip this section.

- **Layers with one job each.** A transport (HTTP, a file) knows nothing of the domain. A service
  built on it speaks one API. Persistence and features build on services. A module depends only
  on layers below it. Where two modules' models meet, an adapter in the module that imports both
  translates between them, rather than one importing the other. A few lines duplicated across
  modules cost less than coupling them; say so in a comment where it happens.
- **A protocol at every seam.** Anything a test must replace is a protocol marked `@Mockable`.
  Its production conformer is internal and takes the protocol's name with a leading underscore
  (`_SearchService`), so autocomplete offers the protocol. Beside it, a `Factory` on `Container`
  (DependencyInjection) returns it as the protocol, scoped on purpose: `.cached` for one instance
  that holds state, `.shared` for one instance while anyone holds it, unique otherwise. Callers
  resolve it with `@Injected`, `@LazyInjected` or `@ConstructorInjected`, never by naming the
  conformer.
- **The executable is the composition root.** Modules ship working defaults (an in-memory store);
  the executable registers what production swaps in (the store on disk) at startup.
- **Async work is a pipeline of values.** With Afluent, a call returns a lazy unit of work
  (`DeferredTask`) built from operators (`flatMap`, `tryMap`, `decode`, `handleEvents`,
  `tryCatch`, and `shareFromCache` so identical simultaneous requests make one call). Nothing runs
  until `execute()`, so callers compose, retry and cancel it freely.
- **Time is a dependency.** Code that waits, debounces or times out takes a clock registered on
  `Container` (`AnyClock<Duration>`), never an inline `Task.sleep` or `ContinuousClock()`. Tests
  register a `TestClock` (swift-clocks) and advance it.
- **State is an enum of what can be true.** A screen, a response or a load is an enum with a case
  per state (`prompt`, `loading`, `results([User])`, `noResults(String)`, `failed`), mapped once
  from the outcome, not optionals and flags that can disagree.
- **Isolation states its reason.** Mutable state reached from async callers lives in an actor, or
  behind `Mutex` where the hops would cost too much; a comment says which and when to switch.
- **Literals checked at compile time.** A literal URL is `#URL("…")` (the URL macro), not
  `URL(string:)!`. A force unwrap or trap that remains has a comment proving it can't fire and
  why a crash beats a thrown error no caller could handle.
- **Logging.** A type that logs has one `private static let logger`: swift-log's
  `Logger(label: "<module>.<Type>")`, or `os.Logger(subsystem:category:)` in Apple-only code,
  keeping user data private. Levels: `debug` a path taken, `info` a notable event, `notice` a
  degraded result (cached data served), `error` a failure; cancellation is not a failure. Tests
  don't pin logs.

### Tests (*default*)

- Swift Testing (`import Testing`, `@Suite`, `@Test`, `#expect`, `#require`). Never XCTest.
- Each test is self-contained and portable: no assertion or setup helpers, not DRY; a test
  copied to another file still works. Shared fixture data in `ExperimentationServiceTestSupport` is tolerated;
  shared assertions are not.
- Test names state the rule they pin ("An empty name throws EmptyName").
- **Sociable.** A test runs the real code under test and its real collaborators wherever they are
  fast and deterministic, and mocks only the seams that reach out (network, disk, clock) or that
  it must steer. Inside `withTestContainer { }`, `Container.x.useProduction()` resolves the real
  subject; its seams get mocks.
- **Shape.** Arrange; then act on `sut`; then assert, with a blank line between. Name the values
  `expected…` and `actual`. Where the call itself is the rule, `verify(mock)` pins it:
  `.called(.once)`, or `.called(.never)` for one that must not happen.
- **Deterministic concurrency.** Never sleep to let something happen. Order concurrent work with
  gates the test opens (a stub that awaits a `SingleValueSubject` the test sends) and advance a
  `TestClock`. When the order of nonisolated work matters, give each test its own serial executor
  (Afluent): `let executor: QueueExecutor = .queue(label: "<test>")`, run the body under
  `withTaskExecutorPreference(executor) { … }`, and start each reader with
  `Task(executorPreference: executor) { … }`. That holds the order only while the suite, the test
  and the reader closures are nonisolated (an actor, `@MainActor` included, beats the preference)
  and nothing suspends between a reader's gate and its read. `QueueExecutor` needs Dispatch, so
  such tests sit under `#if canImport(Dispatch)`. Don't use swift-concurrency-extras'
  `withMainSerialExecutor` in a target `swift test` runs: it swaps a process-wide hook, and since
  `swift test` runs every target in one process, suites swap it under each other.
  A suite that awaits carries `.timeLimit(.minutes(1))`, so a hang fails rather than stalls.
- **Unhappy paths.** Every failure a seam can produce (a timeout, no network, a malformed
  response, a missing resource) has a test of what the caller sees.
- Tests may call underscored and `package` API.
- Test doubles come from [Mockable](https://github.com/Kolos65/Mockable): mark the protocol at the
  seam `@Mockable` and use the generated `Mock<Protocol>` (`given`, `when`, `verify`), registered
  in the test's `withTestContainer { }`, never a hand-written double. Mocks exist only in debug
  builds, so a `PerformanceTests` target never uses one.
- Property tests use swift-property-based (`import PropertyBased`, `propertyCheck`).
- Randomized tests are seeded so a failure reproduces from its seed alone: a SwiftPRNG generator
  drawn through its platform-stable `uniform(in:)`, `integer(in:)` and `bernoulli(_:)`, never the
  standard library's `random(in:using:)`, whose answers may change between Swift releases.

### Docs (*default*)

- Describe the current API. No history ("previously", "renamed"), design debates, comparisons
  with other libraries, or benchmark numbers in doc comments or READMEs. Complexity bounds are
  fine.
- Doc comments: a one-line summary, then parameters, return value, complexity, and what traps or
  throws.
- `//` comments say why, where the code makes a choice a reader would question: the data
  structure, an actor over a `Mutex`, deliberate duplication, a force unwrap, the package rejected
  and when it would become the right one. Doc comments describe the API; these record decisions. A
  comment that restates the code is deleted.
- The README's examples are tests (`Tests/ExperimentationServiceTests`).
- The README is the front page: what the project is, how to install or run it, one short example,
  and links. Everything else (guides, every option, reference) goes in the DocC catalogs, which
  the README links to. A section that grows past a screen moves out there.
- Run prose docs (READMEs, DocC articles, doc comments, this file and `docs/agents/`) through the
  `humanizer` skill (`/humanizer`) before committing them; not code, `//` comments, commit
  messages or backlog items.

### Git (*default*)

- Commit message style: `[main] - <summary>`, no trailers (no co-author or session lines).
  `.claude/settings.json` sets Claude Code's `attribution` to empty, so it adds none; leave out
  any your session's instructions still ask for.
- One commit per finished feature or fix, after its suites pass.
- Never file bugs with third-party projects; record them locally.

## API conventions (*default*)

### Errors

- **Everything that can fail throws** a typed, payload-free error from its one spelling
  (`Greeting(name:)` throws `EmptyName`). There are no second throwing spellings, no nil-returning
  variants and no traps that can fire at run time; `try?` gives `nil`. Spellings that trap, each
  with a throwing twin, suit only a benchmarked library whose API runs in its callers' hot loops
  (graphs, collections, numeric kernels), which the project template renders with
  `--performance`; its README says when that fits. Anywhere else, and wherever input comes from
  users, the network or files, keep throwing: a caller can ignore an error, but not a crash.
- **Invariant-breaking mutations throw on the plain spelling** and change nothing, with one typed
  error per invariant whose cases make a single `catch` exhaustive.
- **Queries whose failure is the answer return a witness** (`findCycle() -> Cycle?`), not an
  error.

### Shapes

- Results are dedicated types, not tuples.
- Lazy views end in `View`; the materialized form drops the suffix.
- Materializing operations are static factories on a target the caller picks.
