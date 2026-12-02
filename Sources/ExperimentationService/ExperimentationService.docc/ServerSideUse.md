# Server-side use

Serve many users from one process, with each request evaluating flags for its own context.

## One client for every request

A server makes one ``/FeatureFlags/FlagClient`` when it starts and shares it across requests.
Every request then reads the same vendors' fetched values and the same circuit breakers, and each
request passes its user's ``/FeatureFlags/EvaluationContext`` to every call.

Locks belong to one subject. The client keeps each under the flag's key and the context's
targeting key (``/FeatureFlags/LockKey``), so one user's lock never pins another's value. A vendor
that evaluates per context, such as ``/OFREPVendorModule/OFREPVendor``, keeps each context's
values apart too.

Overrides and circuit breakers belong to the whole process. A tripped breaker shuts its feature
off for every user.

## Handle a request

Each request builds its context, waits for the vendors to be ready for it with
``/FeatureFlags/FlagClient/prepare(for:)``, then evaluates. When the user's session ends,
``/FeatureFlags/FlagClient/unlockAll(in:)`` drops that user's locks:

```swift
func makeFlagClient(flagsServer: URL) -> FlagClient {
    FlagClient(vendor: OFREPVendor(baseURL: flagsServer))
}

let checkoutLayout = FeatureFlag("checkout-layout", default: "classic")

func checkoutPage(for userID: String, client: FlagClient) async -> String {
    let context = EvaluationContext(targetingKey: userID)
    await client.prepare(for: context)
    return client.lock(checkoutLayout, in: context)
}

func endSession(for userID: String, client: FlagClient) {
    client.unlockAll(in: EvaluationContext(targetingKey: userID))
}
```

The functions are plain `async` functions, so they fit any server framework: call them from a
route handler with the user the request came from. `prepare(for:)` never throws. A vendor that
couldn't fetch a context's values throws from its resolve, and the flag gets the next vendor's
answer or its default, as everywhere else.

## Keep locks bounded

``/FeatureFlags/InMemoryLockStore`` keeps every lock until it is removed. On a server the store
grows with every user served, so end each user's locks when their session ends, with
``/FeatureFlags/FlagClient/unlockAll(in:)`` or ``/FeatureFlags/LockStore/removeAll(forTargetingKey:)``.
Locks live in memory alone: a restarted process starts with none.

## Remote values for each context

``/OFREPVendorModule/OFREPVendor`` fetches every flag's value for a context in one request. The
first resolve for a context it hasn't seen throws `VendorError.notReady` and fetches that context
in the background. Requests for the same context share one fetch, and the vendor reports the keys
it fetched through ``/FeatureFlags/Vendor/changes`` when they land, so streams of those flags
update. Awaiting `prepare(for:)` first means the request evaluates with the context's values rather
than the defaults. Cancelling the task that awaits it returns at once, and the fetch carries on for
the requests after it, so a route can bound the wait with a timeout.

The vendor keeps the values of the contexts used most recently, up to the
``/OFREPVendorModule/OFREPVendor/ContextCacheLimits`` it is given. Set its count limit above the
number of users served at once, since each context dropped costs a request when its user comes
back. A context resolved `maxAge` after its last fetch is fetched again in the background, and the
vendor answers with what it has until then. ``/OFREPVendorModule/OFREPVendor/run(pollingEvery:)``
polls the vendor's own context alone, so a context no request asks for is never fetched again.

A 429 or a 503 with a `Retry-After` holds back every request the vendor sends, for every context,
until the wait has passed. Meanwhile a context it hasn't fetched yet gets the flags' defaults.

```swift
let limits = try OFREPVendor.ContextCacheLimits(countLimit: 10_000, maxAge: .seconds(30))
let vendor = OFREPVendor(baseURL: flagsServer, contextCacheLimits: limits)
```

An empty context stands for the vendor's own context, the one it was made with, which is empty
unless given.
