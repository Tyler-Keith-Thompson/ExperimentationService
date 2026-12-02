# Precedence

The order in which a client looks for a flag's value, and how an evaluation reports which source
answered.

## The order

``/FeatureFlags/FlagClient/evaluation(of:in:)`` takes the first of these that has a value for the
flag:

| Source | Reason |
|---|---|
| A ``/FeatureFlags/CircuitBreaker`` guarding the flag that app code, an override, its vendor flag or a health check has tripped, which gives its off value | ``/FeatureFlags/FlagEvaluation/Reason/circuitBreaker`` |
| An override in the client's ``/FeatureFlags/OverrideStore`` | ``/FeatureFlags/FlagEvaluation/Reason/override`` |
| The value the flag was locked at for the context's subject in the client's ``/FeatureFlags/LockStore`` | ``/FeatureFlags/FlagEvaluation/Reason/locked`` |
| The first vendor, in priority order, whose answer the flag's type holds | ``/FeatureFlags/FlagEvaluation/Reason/resolved(by:)``, with the vendor's ``/FeatureFlags/Vendor/name`` |
| The flag's default value | ``/FeatureFlags/FlagEvaluation/Reason/default``, or ``/FeatureFlags/FlagEvaluation/Reason/error(_:)`` when a vendor threw or answered with another type |

The search stops at the first source with a value. While a breaker is tripped, no override, lock
or vendor is read for the flag; while a flag has an override, no vendor is asked. A breaker's vendor
flag (``/FeatureFlags/CircuitBreaker/vendorKey``) is read from the vendors alone, before the flag's
own sources, so no override or lock of that key trips or resets the breaker.

## Each source in turn

```swift
let payments = CircuitBreaker("payments")
let limit = FeatureFlag("checkout-limit", default: 1)
    .guarded(by: payments, whenTripped: 0)
let vendor = StaticVendor(["checkout-limit": .int(5)])
let client = FlagClient(vendor: vendor)

client.evaluation(of: limit)  // 5, .resolved(by: "StaticVendor")

client.lock(limit)
vendor.updateValue(.int(8), forKey: "checkout-limit")
client.evaluation(of: limit)  // 5, .locked

try client.setOverride(.int(10), for: limit)
client.evaluation(of: limit)  // 10, .override

client.trip(payments)
client.evaluation(of: limit)  // 0, .circuitBreaker
```

Resetting the breaker gives the flag its override again. Removing the override then gives it its
locked value, and unlocking it gives it the vendor's answer.

## The default and errors

A flag that no source answers for has its default value. The reason says whether a vendor
wasn't ready, failed or answered with another type on the way:

```swift
let checkoutLimit = FeatureFlag("checkout-limit", default: 1)

FlagClient(vendors: []).evaluation(of: checkoutLimit)  // 1, .default

let mismatched = FlagClient(vendor: StaticVendor(["checkout-limit": .string("five")]))
mismatched.evaluation(of: checkoutLimit)  // 1, .error(.typeMismatch)
```

``/FeatureFlags/FlagEvaluation/ErrorCode/vendorNotReady`` reports a vendor that threw
``/FeatureFlags/VendorError/notReady`` because it has no values yet,
``/FeatureFlags/FlagEvaluation/ErrorCode/vendorFailure`` one that threw
``/FeatureFlags/VendorError/failed``, and ``/FeatureFlags/FlagEvaluation/ErrorCode/typeMismatch``
one that answered with a value the flag's type can't hold. With several vendors, the code is the
first failure in vendor order, and an evaluation reports it only when no vendor gave a usable
answer.

## Values of the wrong type

``/FeatureFlags/FlagClient/setOverride(_:for:)`` throws ``/FeatureFlags/TypeMismatch`` for a
value the flag's type can't hold, and stores nothing. A store may still hold an override or a lock
of another type, such as one kept from before the flag's type changed. The client skips it and
asks the next source.
