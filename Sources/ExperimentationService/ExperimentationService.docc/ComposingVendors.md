# Composing vendors

Put several vendors behind one client, in priority order.

## Priority order

``/FeatureFlags/FlagClient/init(vendors:overrides:locks:breakers:reporter:)`` takes its vendors highest
priority first. For each flag, the client asks them in turn and takes the first answer the flag's
type holds. A vendor passes the flag to the next one when it:

- returns `nil`, because it doesn't know the key;
- throws ``/FeatureFlags/VendorError``, because it has no values yet or its service failed;
- answers with a value the flag's type can't hold.

When none of them has a usable answer, the flag has its default value. The evaluation's reason
names the vendor that answered, by its ``/FeatureFlags/Vendor/name``, so give two vendors of one
type different names:

```swift
let remote = StaticVendor(["new-checkout": .bool(false)], name: "remote")
let bundled = StaticVendor(["new-checkout": .bool(true), "dark-mode": .bool(true)], name: "bundled")
let client = FlagClient(vendors: [remote, bundled])

client.evaluation(of: FeatureFlag("new-checkout", default: true))  // false, .resolved(by: "remote")
client.evaluation(of: FeatureFlag("dark-mode", default: false))  // true, .resolved(by: "bundled")
```

A ``/FeatureFlags/StaticVendor`` last in the list gives every flag a value the app chose for when
the vendors above it have none, such as before a remote vendor's first fetch.

## Values from a JSON document

``/JSONVendorModule/JSONVendor`` answers from a JSON object of flag values, by key: a file the app
bundles, or bytes it downloads. Reading the bytes is the app's job.
``/JSONVendorModule/JSONVendor/reload(_:)`` replaces the values and reports each key it changed.
Both throw ``/JSONVendorModule/MalformedDocument`` for bytes that aren't a JSON object.

```swift
import ExperimentationService
import Foundation

let document = Data(#"{"new-checkout": true, "checkout-limit": 5}"#.utf8)
let json = try JSONVendor(document, name: "bundled")
let client = FlagClient(vendor: json)

client.value(of: FeatureFlag("checkout-limit", default: 3))  // 5

try json.reload(Data(#"{"new-checkout": false}"#.utf8))
client.value(of: FeatureFlag("checkout-limit", default: 3))  // 3
```

## Values from an OFREP server

``/OFREPVendorModule/OFREPVendor`` evaluates every flag for a context at once through the
OpenFeature Remote Evaluation Protocol, so it reaches flagd, GO Feature Flag and other OFREP
servers. It answers from what its last successful refresh fetched. It throws
`VendorError.notReady` until its first refresh finishes, and `VendorError.failed` while every refresh so far has failed. Behind it, a
bundled vendor answers until then:

```swift
func makeClient(flagsServer: URL, userID: String) -> FlagClient {
    let ofrep = OFREPVendor(baseURL: flagsServer, context: EvaluationContext(targetingKey: userID))
    let bundled = StaticVendor(["new-checkout": .bool(false)], name: "bundled")
    return FlagClient(vendors: [ofrep, bundled])
}
```

Start polling with ``/OFREPVendorModule/OFREPVendor/run(pollingEvery:)`` in a task that lives as
long as the vendor, or fetch once with ``/OFREPVendorModule/OFREPVendor/refresh()``. The vendor's
own context is the one an empty context stands for, so an app that evaluates without a context gets
its user's values; ``/OFREPVendorModule/OFREPVendor/refresh(for:)`` switches it to another. Any
other context a client passes gets that context's own values, fetched the first time it is asked
for, as <doc:ServerSideUse> describes.

## Vendors with SDKs of their own

Vendors that ship their own SDK, such as Unleash, LaunchDarkly, PostHog, Statsig, ConfigCat and
Split, have example adapters in the
[repository's `Examples` package](https://github.com/Tyler-Keith-Thompson/ExperimentationService/tree/main/Examples).
The library doesn't depend on those SDKs. Copy the adapter you need into your app, along with its
tests. <doc:WritingAVendor> shows how to write one for another service.
