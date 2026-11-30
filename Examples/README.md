# Examples

Example apps for the Apple platforms ExperimentationService supports, as a SwiftPM package that depends on the
library by path (`..`), so the published package never depends on what the examples use.

| Path | What it is |
|---|---|
| `Sources/ExampleViews` | `ExampleView`, the SwiftUI screen the apps share, and `FlagClient.example`, the flags it reads |
| `Tests/ExampleViewsTests` | Its tests (`just examples-test`) |
| `Apps/ExampleApp` | The app: one `@main` source; Bazel applications for iPhone and iPad, Mac, visionOS and watchOS |
| `Sources/UnleashExample` | `UnleashVendor`, a vendor over Unleash's Swift SDK (see below) |
| `Tests/UnleashExampleTests` | Its tests, against a recorded Frontend API response |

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
