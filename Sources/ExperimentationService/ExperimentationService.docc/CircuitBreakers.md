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

``/FeatureFlags/FlagClient/trip(_:)`` gives every flag the breaker guards its off value, for
reason ``/FeatureFlags/FlagEvaluation/Reason/circuitBreaker``, whatever its override, its lock or
its vendors say. ``/FeatureFlags/FlagClient/reset(_:)`` lets those flags resolve as they did
before.

```swift
let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true), "apple-pay": .bool(true)]))

client.trip(payments)
client.value(of: newCheckout)  // false
client.value(of: applePay)  // false
client.state(of: payments)  // .tripped

client.reset(payments)
client.value(of: newCheckout)  // true
```

A flag may be guarded by several breakers, and any one of them tripped shuts it off. When several
are tripped, the flag has the off value of the breaker it was guarded by first.

## Watch a breaker

``/FeatureFlags/FlagClient/states(of:)`` gives a breaker's state, then its state again each time
it changes. Each guarded flag's ``/FeatureFlags/FlagClient/values(of:in:)`` also emits its off
value when the breaker trips.

```swift
var states = client.states(of: payments).makeAsyncIterator()
try await states.next()  // .reset
client.trip(payments)
try await states.next()  // .tripped
```

## Where states are kept

A client keeps its breakers' states in a ``/FeatureFlags/CircuitBreakerStore``.
``/FeatureFlags/InMemoryCircuitBreakerStore`` is the one it has unless it is given another, with
every breaker reset, and it keeps its states for the life of the process. Start one with breakers
already tripped, or conform a type of your own to keep states across launches:

```swift
let breakers = InMemoryCircuitBreakerStore(tripped: [payments])
let guarded = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]), breakers: breakers)

guarded.value(of: newCheckout)  // false
```

``/FeatureFlagsDebugDrawer`` has a DebugDrawer plugin that trips and resets breakers in a running
app.
