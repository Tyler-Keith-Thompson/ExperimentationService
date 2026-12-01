# Examples

Example apps for the Apple platforms ExperimentationService supports, as a SwiftPM package that depends on the
library by path (`..`), so the published package never depends on what the examples use.

| Path | What it is |
|---|---|
| `Sources/ExampleViews` | `ExampleScreen`, the SwiftUI screen the apps share, the flags it reads, and the debug drawer plugins over them (see below) |
| `Tests/ExampleViewsTests` | Its tests (`just examples-test`) |
| `Apps/ExampleApp` | The app: one `@main` source; Bazel applications for iPhone and iPad, Mac, visionOS and watchOS |
| `Sources/UnleashExample` | `UnleashVendor`, a vendor over Unleash's Swift SDK (see below) |
| `Tests/UnleashExampleTests` | Its tests, against a recorded Frontend API response |
| `Sources/LaunchDarklyExample` | `LaunchDarklyVendor`, a vendor over LaunchDarkly's Swift SDK (see below) |
| `Tests/LaunchDarklyExampleTests` | Its tests, against a recorded evaluation response and stream patch |
| `Sources/PostHogExample` | `PostHogVendor`, a vendor over PostHog's Swift SDK (see below) |
| `Tests/PostHogExampleTests` | Its tests, against a recorded `/flags` response |
| `Sources/StatsigExample` | `StatsigVendor`, a vendor over Statsig's Swift SDK (see below) |
| `Tests/StatsigExampleTests` | Its tests, against a recorded `/v1/initialize` response |
| `Sources/ConfigCatExample` | `ConfigCatVendor`, a vendor over ConfigCat's Swift SDK (see below) |
| `Tests/ConfigCatExampleTests` | Its tests, against a recorded `config_v6.json` and ConfigCat's own evaluation test matrix |
| `Sources/SplitExample` | `SplitVendor`, a vendor over Split's Swift SDK (see below) |
| `Tests/SplitExampleTests` | Its tests, against `/splitChanges` and `/memberships` responses and Split's own MurmurHash3 vectors |

SwiftPM builds and tests the package (`just examples-test`). The apps need application bundles,
which SwiftPM doesn't make, so Bazel builds them from the hand-written `BUILD.bazel` files here.
Every one of those targets is `manual`, so the library's `bazel test //...` leaves them out; the
recipes name them:

| Recipe | Builds |
|---|---|
| `just example-ios` | The iPhone and iPad app, for the simulator |
| `just example-mac` | The Mac app |
| `just example-visionos` | The visionOS app, for the simulator |
| `just example-watchos` | The watchOS app, for the simulator |
| `just examples` | All four, then `just examples-test` |

`just generate` gives each app a scheme in the Xcode project. Mac Catalyst has no rules_apple rule;
to run the iOS app on a Mac, use the Mac app, or "My Mac (Designed for iPad)" from Xcode.

## The example screen

Every app shows the same screen, a checkout. It shows how an app reads flags through
ExperimentationService and changes them while it runs:

- `FlagClient.example()` reads its flags from a `JSONVendor` over a document bundled in the app.
  The document turns the `new-checkout` flag on and assigns the `singlePage` variant of the
  `checkout-layout` experiment.
- The `payments` circuit breaker guards `new-checkout`. While it's tripped, the flag is off whatever
  the document or an override says, and the screen says the new checkout is shut off.
- `exampleViewStates()` gives the screen its state, then a new one each time the flag, the
  experiment or the breaker changes. It follows them with `FlagClient`'s streams: `values(of:)`,
  `variants(of:)` and `states(of:)`. `ExampleScreen` shows each state as it arrives.
- The Open Debug Drawer button opens DebugDrawer, as does Debug > Toggle Debug Drawer (Control-D)
  on platforms with menus. Its Feature Flags plugin lists the flag and the experiment and overrides
  them. Its Circuit Breakers plugin trips and resets `payments`. The screen changes as you do.
  Trips live in the client's memory, so a relaunch resets the breaker, while flag overrides are
  stored and apply again at the next launch. On watchOS the drawer covers the screen as a list.

The app installs both plugins at launch, in `Apps/ExampleApp/ExampleApp.swift`; copy that wiring
into your own app. Release builds compile the same code, but DebugDrawer's calls do nothing there
and the drawer has no plugins, so the screen shows no Open Debug Drawer button and the app has no
Debug menu.

## Unleash

`UnleashVendor` answers flags from Unleash's Frontend API through Unleash's Swift SDK,
[unleash-proxy-client-swift](https://github.com/Unleash/unleash-proxy-client-swift). It is an
example to copy into an app, not part of the library.

```swift
let vendor = UnleashVendor(configuration: try UnleashConfiguration(
    frontendURL: settings.unleashFrontendURL,
    clientKey: settings.unleashFrontendToken
))
let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
```

- `start(for:)` sends the context to the SDK, which fetches the toggles and then polls every
  `refreshInterval`. The targeting key becomes Unleash's `userId`, and each attribute becomes a
  property: text as it is, other values as JSON. Run it again to switch context.
- A toggle with an enabled variant answers with the variant's name, so read it as an `Experiment`
  whose variant names match Unleash's. Any other toggle answers with whether it is enabled.
- A toggle missing from the last fetch answers `nil`, so the client asks its next vendor and then
  uses the default. The Frontend API leaves out disabled toggles, so they get the same treatment.
- After each fetch, `changes` gives the names of the toggles it added, changed or removed.

The SDK builds only for Apple platforms. `Package.swift` declares it only on an Apple host, and the
target's sources and tests sit under `#if canImport(UnleashProxyClientSwift)`, so on Linux the
package still builds, with this target empty.

## LaunchDarkly

`LaunchDarklyVendor` answers flags from LaunchDarkly through its Swift SDK,
[ios-client-sdk](https://github.com/launchdarkly/ios-client-sdk). Like the Unleash vendor, it's an
example to copy into an app, not part of the library.

```swift
let vendor = LaunchDarklyVendor(configuration: try LaunchDarklyConfiguration(
    mobileKey: settings.launchDarklyMobileKey
))
let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
```

- `start(for:)` starts the SDK the first time and switches its context after that. It ends once
  the context's flags have arrived, or throws `LaunchDarklyStartError.timedOut` after
  `startWaitTime`, while the SDK keeps trying. The SDK streams updates and handles reconnecting and
  backoff itself. On watchOS it polls instead.
- The context maps the way LaunchDarkly's OpenFeature providers map one. The targeting key becomes
  the key, and the `kind` attribute sets the kind (`user` if absent). The `name` and `anonymous`
  attributes set those fields, and `privateAttributes` lists the attributes to keep out of
  analytics events. Every other attribute becomes a custom attribute. A context with no key is
  anonymous, and the SDK generates a key for it.
- A flag's JSON value comes back as a `FlagValue`. A flag the SDK doesn't have, or one whose value
  is null, answers `nil`, so the client moves on to its next vendor.
- After a start, `changes` gives the key of each flag an update changes. It ends when the vendor is
  released.
- The SDK keeps one client per process, so an app should make one vendor. A second vendor's start
  switches the existing client to its context, for both vendors, rather than starting another.
  Releasing the vendor that started the client closes it; releasing any other leaves it running.
- `startWaitTime` must be more than zero; the configuration throws
  `LaunchDarklyConfiguration.InvalidArgument.nonPositiveStartWait` otherwise.

The SDK builds only for Apple platforms. As with Unleash, `Package.swift` declares it only on an
Apple host, and its sources and tests sit under `#if canImport(LaunchDarkly)`.

## PostHog

`PostHogVendor` answers flags from PostHog through its Swift SDK,
[posthog-ios](https://github.com/PostHog/posthog-ios). Like the others, it's an example to copy
into an app, not part of the library.

```swift
let vendor = PostHogVendor(configuration: try PostHogConfiguration(
    projectToken: settings.postHogProjectToken,
    host: settings.postHogHost
))
let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
```

- `start(for:)` makes the targeting key PostHog's distinct ID (no key means an anonymous person)
  and sends each attribute as a person property for flags. Then it loads the flags. Switching
  from one identified person to another resets the SDK first, as PostHog's docs say to do on
  log-out.
- A multivariate flag answers with its variant's key, so read it as an `Experiment`. Any other
  flag answers with whether it's enabled. A flag the SDK doesn't have answers `nil`.
- `payload(of:as:)` reads a flag's JSON payload as any `FlagValueConvertible` type, a `Codable`
  struct included. It throws `TypeMismatch` when the payload has another shape.
- Until a load finishes, resolving throws `VendorError.notReady`, and after a failed one while the
  SDK holds no flags it throws `VendorError.failed`, so flags get their defaults. `status` gives
  the reason as a
  `PostHogVendor.Failure` (`serverError`, `malformedResponse`, `unreachable`, ...). After a failure
  with flags held, the status is `stale` and the vendor keeps answering.
- After each load, `changes` gives the key of each flag whose value or payload changed. It ends
  when the vendor is released.
- The vendor makes its own SDK instance with `PostHogSDK.with` and closes it when released. It
  never touches `PostHogSDK.shared`. The SDK keeps one store on disk per project token, so make
  one vendor per token.
- `Container.postHogTransport` sends the SDK's `/flags` requests. That's how the vendor learns
  why a load failed, and it's the seam the tests answer with recorded responses.

The SDK builds only for Apple platforms. `Package.swift` declares it only on an Apple host, with
no traits, so session replay, crash reporting and surveys are left out. Its sources and tests sit
under `#if canImport(PostHog)`.

## Statsig

`StatsigVendor` answers flags from Statsig's feature gates, dynamic configs and experiments
through its Swift SDK, [statsig-kit](https://github.com/statsig-io/statsig-kit). Like the others,
it's an example to copy into an app, not part of the library.

```swift
let vendor = StatsigVendor(configuration: try StatsigConfiguration(
    sdkKey: settings.statsigClientKey
))
let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
let refreshing = Task { await vendor.run() }
```

- `start(for:)` makes the targeting key Statsig's user ID and loads that user's values. The text
  attributes `email`, `ip`, `country`, `locale`, `appVersion` and `userAgent` fill the user's
  fields of those names, and a `customIDs` structure sets its custom IDs. Every other attribute
  becomes a custom field.
- A gate's name answers with whether it passes. A dynamic config's or experiment's name answers
  with its parameters as a structure, so a `Codable` struct can read it. `name.parameter` answers
  with one parameter, so read an experiment's variant as an `Experiment` keyed that way. A key the
  SDK has no value for answers `nil`, and the client moves on to its next vendor.
- Reading a value logs Statsig's exposure for it, which experiments count. The SDK hashes names
  itself, so keys are the names as the Statsig console shows them.
- `run()` refreshes the values each time they're `refreshInterval` old (60 seconds by default),
  on `Container.statsigClock`, until its task is cancelled. That task holds the vendor, so the
  vendor and its SDK client stay alive until you cancel it.
- Until a load finishes, resolving throws `VendorError.notReady`, and after a failed one while the
  SDK holds no values for the user it throws `VendorError.failed`, so flags get their defaults.
  `status` gives the reason as a
  `StatsigVendor.Failure` (`serverError`, `malformedResponse`, `unreachable`, ...). After a failure
  with values held, the status is `stale` and the vendor keeps answering.
- After each load, `changes` gives the key of each value that changed, among the keys resolved so
  far. The response names everything by a hash, so the vendor can only compare keys someone has
  asked for. After a start, or when the vendor starts or stops answering, it gives every key
  resolved so far. It ends when the vendor is released.
- The vendor makes its own `StatsigClient` and shuts it down when released. It never touches the
  SDK's static `Statsig`. Make one vendor per SDK key.
- `Container.statsigTransport` sends every request the SDK makes. That's how the vendor learns why
  a load failed, and it's the seam the tests answer with recorded responses.

The SDK builds only for Apple platforms. `Package.swift` declares it only on an Apple host, and its
sources and tests sit under `#if canImport(Statsig)`.

## ConfigCat

`ConfigCatVendor` answers flags from ConfigCat's feature flags and settings through its Swift SDK,
[swift-sdk](https://github.com/configcat/swift-sdk). Like the others, it's an example to copy into
an app, not part of the library.

```swift
let vendor = ConfigCatVendor(configuration: try ConfigCatConfiguration(
    sdkKey: settings.configCatSDKKey
))
let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
let refreshing = Task { await vendor.run() }
```

- The SDK downloads the config and evaluates its targeting rules and percentage options on the
  device, so the vendor evaluates for the context each flag is read in. An empty context, which is
  what the client passes when you name none, stands for the context of the latest `start(for:)`.
- The targeting key becomes the ConfigCat user's identifier, which percentage options bucket by.
  The text attributes `email` and `country` fill the user's fields of those names, and every other
  attribute becomes a custom attribute.
- A feature flag answers with a Boolean, and a setting with its text, whole number or decimal. A
  key the config doesn't have answers `nil`, and the client moves on to its next vendor.
- `run()` downloads the config again each time it's `refreshInterval` old (60 seconds by default),
  on `Container.configCatClock`, until its task is cancelled. The vendor polls manually rather
  than with the SDK's auto polling, whose timer no test can advance. That task holds the vendor,
  so the vendor and its SDK client stay alive until you cancel it.
- Until a download finishes, resolving throws `VendorError.notReady`, and after a failed one while
  the SDK holds no config it throws `VendorError.failed`, so flags get their defaults. `status`
  gives the reason as a
  `ConfigCatVendor.Failure` (`invalidSDKKey`, `serverError`, `malformedResponse`, `unreachable`,
  `sdkKeyInUse`, ...). After a failure with a config held, the status is `stale` and the vendor
  keeps answering.
- After each download that changes the config, `changes` gives the key of each value that changed,
  among the keys resolved so far, in any context they were resolved in. A download that finds the
  config unchanged (a 304 for the ETag the SDK holds) gives nothing. After a start, or when the
  vendor starts or stops answering, it gives every key resolved so far. It ends when the vendor is
  released.
- The SDK keeps one client per SDK key, process-wide. The vendor makes the client for its key at
  its first load and closes it when released. If another vendor's client still holds the key, the
  vendor's loads fail with `sdkKeyInUse` and leave that client alone. Its first load after the
  other vendor is released succeeds, so release a vendor before making its replacement, or start
  the replacement again afterwards. The vendor keeps the config in memory, not in the SDK's
  `UserDefaults` cache.
- `Container.configCatTransport` sends every request the SDK makes. That's how the vendor tells a
  rate limit from a server error, and it's the seam the tests answer with recorded responses.

The SDK builds only for Apple platforms. `Package.swift` declares it only on an Apple host, and its
sources and tests sit under `#if canImport(ConfigCat)`.

## Split

`SplitVendor` answers flags from Split (Harness Feature Management and Experimentation) through its
Swift SDK, [ios-client](https://github.com/splitio/ios-client). Like the others, it's an example to
copy into an app, not part of the library.

```swift
let vendor = SplitVendor(configuration: try SplitConfiguration(
    sdkKey: settings.splitSDKKey
))
let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
let refreshing = Task { await vendor.run() }
```

- The SDK downloads the feature flag definitions and the key's segments, and evaluates treatments
  on the device, for one key per client. So the vendor evaluates for the context of the latest
  `start(for:)` and ignores the context a flag is read in.
- The targeting key becomes Split's matching key, which individual targets and segments match. A
  text `bucketingKey` attribute becomes the bucketing key, which percentage rollouts bucket by.
  Every other attribute goes to Split's attribute matchers.
- A feature flag answers with its treatment as text (`"on"`, `"off"` or any treatment it defines),
  so read it as a `String` flag or an `Experiment`. The key `name.config` answers with the
  configuration attached to the treatment of the flag `name`, read from its JSON. A flag the SDK
  doesn't hold gets Split's `control` treatment, which answers `nil`, and the client moves on to
  its next vendor.
- Each load makes a new SDK client: the SDK has no call to sync on demand, and its polling and
  streaming run on timers no test can advance. `run()` loads again each time the definitions are
  `refreshInterval` old (60 seconds by default), on `Container.splitClock`. The SDK's cache on disk
  makes that cheap, since a new client asks only for the changes since what it cached. `run()`'s
  task holds the vendor, so the vendor and its SDK client stay alive until you cancel it.
- A load waits until the SDK is ready, up to `readyTimeout` (10 seconds by default). Until one
  finishes, resolving throws `VendorError.notReady`, and after it fails, `VendorError.failed`, so
  flags get their defaults. `status` gives the reason
  as a `SplitVendor.Failure` (`unauthorized`, `serverError`, `malformedResponse`, `unreachable`,
  `timedOut`, `invalidContext`, ...). After a failed refresh the status is `stale` and the vendor
  keeps answering. A failed start for another context stops it answering, so it never answers
  for the previous user.
- After each load, `changes` gives the key of each flag whose answer changed, among the keys
  resolved so far. After a start, or when the vendor starts or stops answering, it gives every key
  resolved so far. It ends when the vendor is released.
- The SDK sends over a URLSession it makes itself, which nothing outside it can configure. So the
  vendor runs a small reverse proxy on 127.0.0.1 (built on swift-nio), points every SDK endpoint at
  it, and sends each request on to Split through `Container.splitTransport`. That's how the vendor
  tells a rate limit from a server error, and it's the seam the tests answer with recorded
  responses. Impressions and events go the same way. A client that a load replaces keeps its route
  until the next one is replaced, so what it flushes as it's destroyed reaches Split. What the last
  client holds when the vendor is released stays in the SDK's cache, and a later client with that
  cache sends it.
- The SDK keeps its cache in a file in the caches directory named for the SDK key. Two vendors with
  one SDK key share it unless their configurations give different `cachePrefix` values.

The SDK builds only for Apple platforms. `Package.swift` declares it, and swift-nio with it, only on
an Apple host, and its sources and tests sit under `#if canImport(Split)`.
