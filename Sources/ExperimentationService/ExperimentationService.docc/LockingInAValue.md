# Locking in a value

Keep a flag at the value it had when a feature started, whatever the vendors answer later.

## Lock when the feature starts

A checkout flow that reads a flag at each step would change layout halfway through if the vendor's
answer changed. ``/FeatureFlags/FlagClient/lock(_:in:)`` stores the flag's current value in the
client's ``/FeatureFlags/LockStore`` and returns it. From then on the flag has that value, for
reason ``/FeatureFlags/FlagEvaluation/Reason/locked``, until
``/FeatureFlags/FlagClient/unlock(_:in:)``.

```swift
let checkoutLayout = FeatureFlag("checkout-layout", default: "classic")
let vendor = StaticVendor(["checkout-layout": .string("single-page")])
let client = FlagClient(vendor: vendor)

client.lock(checkoutLayout)  // "single-page"
vendor.updateValue(.string("stepped"), forKey: "checkout-layout")
client.value(of: checkoutLayout)  // "single-page"
client.lock(checkoutLayout)  // "single-page"

client.unlock(checkoutLayout)
client.value(of: checkoutLayout)  // "stepped"
```

Locking a flag that is already locked keeps the value it was locked at. Each lock and unlock is
reported to the flag's ``/FeatureFlags/FlagClient/values(of:in:)``.

## Each subject has its own locks

A lock belongs to the subject it was taken for. The store keeps it under a
``/FeatureFlags/LockKey``: the flag's key and the targeting key of the context passed to
``/FeatureFlags/FlagClient/lock(_:in:)``. So one client can serve many users, and one user's lock
never pins another's value. Every context without a targeting key shares the anonymous subject's
locks.

```swift
let checkoutLayout = FeatureFlag("checkout-layout", default: "classic")
let vendor = StaticVendor(["checkout-layout": .string("single-page")])
let client = FlagClient(vendor: vendor)
let ada = EvaluationContext(targetingKey: "ada")
let grace = EvaluationContext(targetingKey: "grace")

client.lock(checkoutLayout, in: ada)  // "single-page"
vendor.updateValue(.string("stepped"), forKey: "checkout-layout")
client.value(of: checkoutLayout, in: ada)  // "single-page"
client.value(of: checkoutLayout, in: grace)  // "stepped"

client.unlockAll(in: ada)
client.value(of: checkoutLayout, in: ada)  // "stepped"
```

``/FeatureFlags/FlagClient/unlockAll(in:)`` ends every lock of one subject. A server calls it when
a user's session ends, so the store doesn't keep the locks of everyone it has served.
<doc:ServerSideUse> shows the whole pattern.

## What a flag is locked at

A flag is locked at the first vendor answer its type holds, or its default value when there is
none. ``/FeatureFlags/LockedValue`` holds one or the other: a store can't know a flag's type, so a
default is kept as ``/FeatureFlags/LockedValue/default``. A flag locked at its default keeps it
when a vendor starts answering:

```swift
let banner = FeatureFlag("holiday-banner", default: false)
let vendor = StaticVendor([:])
let client = FlagClient(vendor: vendor)

client.lock(banner)  // false
client.locks.value(for: LockKey(flagKey: "holiday-banner"))  // .default
vendor.updateValue(.bool(true), forKey: "holiday-banner")
client.value(of: banner)  // false
```

Overrides and circuit breakers still rank above a lock. A flag is never locked at its override,
and a tripped breaker's off value replaces the locked value only while the breaker stays tripped.
<doc:Precedence> has the full order.

## Keep locks across launches

``/FeatureFlags/InMemoryLockStore`` is the store a client has unless it is given another, and it
keeps its locks for the life of the process. To keep a feature's value across launches, conform a
type of your own to ``/FeatureFlags/LockStore`` and give it to the client, or start an
`InMemoryLockStore` with the locks you saved:

```swift
let vendor = StaticVendor(["checkout-layout": .string("stepped")])
let saved = InMemoryLockStore([LockKey(flagKey: "checkout-layout"): .value(.string("single-page"))])
let client = FlagClient(vendor: vendor, locks: saved)

client.value(of: FeatureFlag("checkout-layout", default: "classic"))  // "single-page"
```

A store reports the ``/FeatureFlags/LockKey`` of each lock it updates or removes through
``/FeatureFlags/LockStore/changes``, which is how a client's streams hear about them. A stream
for one subject listens only to that subject's locks.
