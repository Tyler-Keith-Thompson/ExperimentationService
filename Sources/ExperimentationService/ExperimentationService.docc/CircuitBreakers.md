# Circuit breakers

Shut off a misbehaving feature at once, over every other source of its flags' values.

## Guard a flag

A ``/FeatureFlags/CircuitBreaker`` is a name whose only job is to shut features off.
``/FeatureFlags/FeatureFlag/guarded(by:whenTripped:)`` returns a copy of a flag that the breaker
guards, with the value the flag has while the breaker is tripped. One breaker can guard many flags.

```swift
let payments = CircuitBreaker("payments")
let newCheckout = FeatureFlag("new-checkout", default: false)
    .guarded(by: payments, whenTripped: false)
let applePay = FeatureFlag("apple-pay", default: false)
    .guarded(by: payments, whenTripped: false)
```

## Trip and reset

``/FeatureFlags/FlagClient/trip(_:by:)`` gives every flag the breaker guards its off value, for
reason ``/FeatureFlags/FlagEvaluation/Reason/circuitBreaker``, whatever its override, its lock or
its vendors say. ``/FeatureFlags/FlagClient/reset(_:by:)`` lets those flags resolve as they did
before.

```swift
let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true), "apple-pay": .bool(true)]))

client.trip(payments)
client.value(of: newCheckout)  // false
client.value(of: applePay)  // false
client.state(of: payments)  // .tripped([.code])

client.reset(payments)
client.value(of: newCheckout)  // true
```

A flag may be guarded by several breakers, and any one of them tripped shuts it off. When several
are tripped, the flag has the off value of the breaker it was guarded by first.

## What trips a breaker

A breaker's state names every ``/FeatureFlags/CircuitBreaker/Source`` that has it tripped:

- ``/FeatureFlags/CircuitBreaker/Source/code``: the app, through `trip(_:)`. It's the source
  `trip(_:by:)` and `reset(_:by:)` use unless you name another.
- ``/FeatureFlags/CircuitBreaker/Source/override``: a person, such as through the debug drawer.
- ``/FeatureFlags/CircuitBreaker/Source/vendor``: a remote vendor's Boolean flag.
- ``/FeatureFlags/CircuitBreaker/Source/healthCheck``: a health check that fails.

Each source's trip stands on its own. A reset by one source leaves the others in place, so the
breaker shuts its flags off until every source that tripped it has reset it.

## Trip from a vendor flag

Give a breaker a ``/FeatureFlags/CircuitBreaker/vendorKey`` to let a remote vendor shut a feature
off without an app release. While the client's vendors answer `true` for that key, the breaker is
tripped by ``/FeatureFlags/CircuitBreaker/Source/vendor``:

```swift
let remote = StaticVendor(["new-checkout": .bool(true), "payments-kill-switch": .bool(true)])
let remoteClient = FlagClient(vendor: remote)
let killable = CircuitBreaker("payments", vendorKey: "payments-kill-switch")
let guardedCheckout = FeatureFlag("new-checkout", default: false)
    .guarded(by: killable, whenTripped: false)

remoteClient.state(of: killable)  // .tripped([.vendor])
remoteClient.value(of: guardedCheckout)  // false

remote.updateValue(.bool(false), forKey: "payments-kill-switch")
remoteClient.value(of: guardedCheckout)  // true
```

The client asks its vendors alone, in priority order, in the context the flag is evaluated for,
and the first Boolean answer decides. Overrides and locks don't stand in for it. An answer of
another type, no answer and a vendor that throws pass the key to the next vendor; with no Boolean
answer at all, the vendor flag trips nothing. The client works this source out each time it reads
the breaker, so only the vendor can end it: a reset from code leaves it in place.
``/FeatureFlags/FlagClient/values(of:in:)`` and ``/FeatureFlags/FlagClient/states(of:in:)`` emit
again when a vendor reports a change to the key.

## Trip from a health check

``/FeatureFlags/FlagClient/monitor(_:every:clock:healthCheck:)`` runs a check at once, then each
next one an interval after the previous one ends, on the clock you give it, until its task is
cancelled. A check that runs longer than the interval delays the next one rather than bringing on
several at once. A check that throws trips the breaker by
``/FeatureFlags/CircuitBreaker/Source/healthCheck``, and the next one that returns resets that
trip:

```swift
struct PaymentsUnavailable: Error {}
var paymentsStates = client.states(of: payments).makeAsyncIterator()
try await paymentsStates.next()  // .reset

let monitoring = Task {
    try await client.monitor(payments, every: .seconds(30), clock: ContinuousClock()) {
        throw PaymentsUnavailable()
    }
}
try await paymentsStates.next()  // .tripped([.healthCheck])
monitoring.cancel()
```

A passing check resets only its own trip, so a breaker the app tripped stays tripped. A check that
ends after its task is cancelled trips nothing, even when it throws. Cancelling the task doesn't
reset the breaker either: a trip from the last failed check stays, so the feature stays off until a
passing check or `reset(payments, by: .healthCheck)` ends it. Every monitor of one breaker trips
and resets the same ``/FeatureFlags/CircuitBreaker/Source/healthCheck`` source, so when two watch
one breaker, a passing check of either ends a trip from a failing check of the other. An interval
of zero or less throws ``/FeatureFlags/NonPositiveHealthCheckInterval`` before any check runs. In
tests, pass a `TestClock` from swift-clocks and advance it.

## Watch a breaker

``/FeatureFlags/FlagClient/states(of:in:)`` gives a breaker's state, then its state again each
time it changes. Each guarded flag's ``/FeatureFlags/FlagClient/values(of:in:)`` also emits its
off value when the breaker trips.

```swift
var states = client.states(of: payments).makeAsyncIterator()
try await states.next()  // .reset
client.trip(payments)
try await states.next()  // .tripped([.code])
```

## Where states are kept

A client keeps its breakers' states in a ``/FeatureFlags/CircuitBreakerStore``, which holds each
source's trip apart. ``/FeatureFlags/InMemoryCircuitBreakerStore`` is the one it has unless it is
given another, with every breaker reset, and it keeps its states for the life of the process.
Start one with breakers already tripped by code, or conform a type of your own to keep states
across launches:

```swift
let breakers = InMemoryCircuitBreakerStore(tripped: [payments])
let guarded = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]), breakers: breakers)

guarded.value(of: newCheckout)  // false
```

``/FeatureFlagsDebugDrawer`` has a DebugDrawer plugin that trips and resets breakers by an
override in a running app, and shows what tripped each one.
