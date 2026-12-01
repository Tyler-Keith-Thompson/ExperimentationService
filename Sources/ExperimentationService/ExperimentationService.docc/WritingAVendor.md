# Writing a vendor

Connect a flag service the library has no vendor for.

## Conform to Vendor

A ``/FeatureFlags/Vendor`` has one requirement that every conformer implements,
``/FeatureFlags/Vendor/resolve(_:in:)``, and two with defaults: ``/FeatureFlags/Vendor/changes``
and ``/FeatureFlags/Vendor/name``. Resolving is synchronous, so a vendor answers from values it
has already fetched; fetch them in the background and keep them in a
``/FeatureFlags/FlagValueStore``. The store answers from its values, and reports the keys a new
set of values changes through its `changes`, which the vendor passes on as its own.

```swift
import ExperimentationService
import Synchronization

final class RemoteConfigVendor: Vendor {
    private let store = FlagValueStore()
    // `false` until the first fetch arrives.
    private let fetched = Atomic(false)

    let name = "RemoteConfig"

    var changes: AnyAsyncSequence<String> {
        store.changes
    }

    func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue? {
        guard fetched.load(ordering: .acquiring) else {
            throw .notReady
        }
        return store[key]
    }

    func receive(_ values: [String: FlagValue]) {
        // Ready first, then the values: a resolve in between answers nil for a moment, and the
        // keys reported next correct it. The other order could report a key while still not ready.
        fetched.store(true, ordering: .releasing)
        store.replaceValues(with: values)
    }
}
```

## Return nil or throw

Return `nil` for a key the vendor doesn't know: the flag has no value there, and the client asks
the next vendor. Throw a ``/FeatureFlags/VendorError`` when the vendor can't answer at all:
``/FeatureFlags/VendorError/notReady`` while it has no values yet, such as before its first fetch,
and ``/FeatureFlags/VendorError/failed`` when its service is unreachable or rejected the request.
The client asks the next vendor in every case. When none answers, the flag has its default value.
The evaluation's reason is ``/FeatureFlags/FlagEvaluation/Reason/default`` for `nil`, and
``/FeatureFlags/FlagEvaluation/Reason/error(_:)`` for a throw, with
``/FeatureFlags/FlagEvaluation/ErrorCode/vendorNotReady`` or
``/FeatureFlags/FlagEvaluation/ErrorCode/vendorFailure`` from the first vendor that threw.

```swift
let vendor = RemoteConfigVendor()
let bundled = StaticVendor(["new-checkout": .bool(false)], name: "bundled")
let client = FlagClient(vendors: [vendor, bundled])
let newCheckout = FeatureFlag("new-checkout", default: false)

client.evaluation(of: newCheckout).reason  // .resolved(by: "bundled")
vendor.receive(["new-checkout": .bool(true)])
client.evaluation(of: newCheckout).reason  // .resolved(by: "RemoteConfig")
```

Answer with the ``/FeatureFlags/FlagValue`` the service gave, whatever the flag's type. The
client converts it, and reports a value the flag's type can't hold as
``/FeatureFlags/FlagEvaluation/ErrorCode/typeMismatch``.

## Report changes

Send the key of each flag whose value changed through `changes`, after the new value is in
place, so a listener that resolves the key again reads it. When the vendor replaces its values,
report only the keys whose values changed, each once. A single-key update may report its key
even when the value is the same. An extra key costs listeners a second resolve rather than a
wrong answer, but after a replacement the conformance check below reports it. Each iterator
hears the changes made from its creation on. A ``/FeatureFlags/FlagValueStore`` does all of this:
``/FeatureFlags/FlagValueStore/replaceValues(with:)`` reports each key whose value differs,
sorted, once the new values are in place.

End the sequence when the vendor's values stop changing, such as when the vendor is released. A
store's `changes` ends when the store is released, so a vendor that holds one ends with it.
Until every source of a ``/FeatureFlags/FlagClient/values(of:in:)`` stream ends, the stream waits
for more. A vendor whose values never change can leave `changes` out: its default is a sequence
that ends at once.

## Test it

Test a vendor through a ``/FeatureFlags/FlagClient``, which is how an app reads it, and assert on
the evaluation:

```swift
@Test("A vendor that hasn't fetched gives a flag its default value, for reason error(vendorNotReady)")
func notFetched() {
    let client = FlagClient(vendor: RemoteConfigVendor())

    let actual = client.evaluation(of: FeatureFlag("new-checkout", default: false))

    #expect(actual == FlagEvaluation(value: false, reason: .error(.vendorNotReady)))
}
```

Then check that it keeps these rules with ``/FeatureFlagsTesting/VendorConformance``. Give it a
way to make the vendor with some values and a way to replace them, and it records an issue for
each rule the vendor breaks. A vendor that never reports a key or never ends its changes keeps
the check waiting, so run it in a suite with a time limit:

```swift
@Test("RemoteConfigVendor keeps the rules of a vendor")
func conformance() async {
    let conformance = VendorConformance(
        makeVendor: { values in
            let vendor = RemoteConfigVendor()
            vendor.receive(values)
            return vendor
        },
        replaceValues: { vendor, values in vendor.receive(values) }
    )

    await conformance.check()
}
```

Code that reads flags doesn't need your vendor in its tests. ``/FeatureFlagsTesting`` has a
``/FeatureFlagsTesting/TestVendor`` to put in its place, and a `flagValues` trait that pins values
for one test, so tests that pin different values can share a vendor and run in parallel:

```swift
@Test("The new checkout is on when the flag is", .flagValues(["new-checkout": .bool(true)]))
func newCheckoutOn() {
    let client = FlagClient(vendor: TestVendor())

    let actual = client.value(of: FeatureFlag("new-checkout", default: false))

    #expect(actual == true)
}
```

The adapters in the
[repository's `Examples` package](https://github.com/Tyler-Keith-Thompson/ExperimentationService/tree/main/Examples)
are fuller references: each wraps a vendor's SDK, reports changes and is tested against recorded
responses.
