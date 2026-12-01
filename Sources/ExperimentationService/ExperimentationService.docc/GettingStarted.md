# Getting started

Add the package, declare a flag, and read its value from a client.

## Install

Add the package to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/Tyler-Keith-Thompson/ExperimentationService", from: "0.0.1"),
],
```

Then add the `ExperimentationService` product to your target. It imports ``/FeatureFlags``,
``/JSONVendorModule`` and ``/OFREPVendorModule``. Add ``/FeatureFlagsTesting`` to your test
targets and ``/FeatureFlagsDebugDrawer`` to an app's debug tools; `import ExperimentationService`
leaves both out.

```swift
.target(name: "MyApp", dependencies: [
    .product(name: "ExperimentationService", package: "ExperimentationService"),
]),
```

## Declare a flag

A ``/FeatureFlags/FeatureFlag`` is a key and the value the flag has when no vendor answers. The
flag's type is the type of that default: `Bool`, `Int`, `Double`, `String`, or a `Codable` type of
your own that conforms to ``/FeatureFlags/FlagValueConvertible``.

```swift
import ExperimentationService

let newCheckout = FeatureFlag("new-checkout", default: false)
let checkoutLimit = FeatureFlag("checkout-limit", default: 3)
```

## Make a client

A ``/FeatureFlags/Vendor`` answers for the keys it knows. A ``/FeatureFlags/FlagClient`` asks its
vendors and turns their answers into each flag's type. ``/FeatureFlags/StaticVendor`` answers from
a dictionary, which suits a first client, tests and previews.

```swift
let vendor = StaticVendor(["new-checkout": .bool(true)])
let client = FlagClient(vendor: vendor)
```

## Read a value

``/FeatureFlags/FlagClient/value(of:in:)`` never throws. A key no vendor knows gives the flag's
default value. ``/FeatureFlags/FlagClient/evaluation(of:in:)`` also says where the value came from.

```swift
client.value(of: newCheckout)  // true
client.value(of: checkoutLimit)  // 3
client.evaluation(of: newCheckout).reason  // .resolved(by: "StaticVendor")
```

A vendor that targets users reads an ``/FeatureFlags/EvaluationContext``: the subject's targeting
key, and attributes its rules can match on. `StaticVendor` gives the same answer for every context.

```swift
let context = EvaluationContext(targetingKey: "user-42", attributes: ["plan": .string("pro")])
client.value(of: newCheckout, in: context)  // true
```

## Follow changes

``/FeatureFlags/FlagClient/values(of:in:)`` gives the flag's current value, then its value again
each time it changes. In an app, iterate it with `for try await` in a task that lives as long as
the screen that shows the flag.

```swift
var values = client.values(of: newCheckout).makeAsyncIterator()
try await values.next()  // true
vendor.updateValue(.bool(false), forKey: "new-checkout")
try await values.next()  // false
```

The stream doesn't repeat a value equal to the one before it. It ends when every source it listens
to has ended, and the in-memory stores a client has by default never end, so it runs until its
task is cancelled.

## Next steps

- <doc:Precedence> lists the sources a value can come from, in order.
- <doc:ComposingVendors> puts several vendors behind one client.
