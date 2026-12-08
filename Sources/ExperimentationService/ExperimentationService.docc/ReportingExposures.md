# Reporting exposures

Tell your analytics which subjects saw each flag's value and each experiment's variant.

## What counts as an exposure

An experiment's results mean something only when they're joined to the subjects who saw each
variant. A ``/FeatureFlags/FlagClient`` given an ``/FeatureFlags/ExposureReporter`` reports an
``/FeatureFlags/Exposure`` each time app code reads a value:

- each call of ``/FeatureFlags/FlagClient/value(of:in:)`` and ``/FeatureFlags/FlagClient/lock(_:in:)``,
  as a flag exposure;
- each call of ``/FeatureFlags/FlagClient/variant(of:in:)`` and
  ``/FeatureFlags/FlagClient/assignment(of:in:)``, as an experiment exposure;
- each element ``/FeatureFlags/FlagClient/values(of:in:)`` and
  ``/FeatureFlags/FlagClient/variants(of:in:)`` emit. A change that leaves the value as it was
  emits nothing, so it reports nothing.

``/FeatureFlags/FlagClient/evaluation(of:in:)`` reports nothing. It's how tools such as the debug
drawer inspect a flag without exposing anyone to it.

An exposure holds the flag's or experiment's key, the value read as a vendor would answer with it,
the reason it had that value, whether a flag or an experiment was read, and the targeting key of
the context it was read for:

```swift
struct PrintingReporter: ExposureReporter {
    func report(_ exposure: Exposure) {
        print(exposure.key, exposure.value, exposure.reason)
    }
}

let client = FlagClient(
    vendor: StaticVendor(["new-checkout": .bool(true)]),
    reporter: PrintingReporter()
)
client.value(of: FeatureFlag("new-checkout", default: false))  // true, and prints the exposure
client.evaluation(of: FeatureFlag("new-checkout", default: false)).value  // true, and prints nothing
```

The client reports every read, from the reading thread. A reporter decides which reads to send
and keeps the work short, queuing anything slow.

## Send them through Traffluent

The `FeatureFlagsTraffluent` module tracks each exposure as a typed
[Traffluent](https://github.com/Tyler-Keith-Thompson/Traffluent) event,
``/FeatureFlagsTraffluent/FlagExposed``, through the tracker your app already delivers from. Add
its product to your target and give the client a ``/FeatureFlagsTraffluent/TrackerExposureReporter``.
The module builds where Traffluent does, on Apple platforms and Linux:

```swift
let tracker = Tracker()
let client = FlagClient(
    vendor: StaticVendor(["new-checkout": .bool(true)]),
    reporter: TrackerExposureReporter(tracker: tracker)
)

client.value(of: FeatureFlag("new-checkout", default: false))  // true, and tracks flag_exposed
client.value(of: FeatureFlag("new-checkout", default: false))  // true, and tracks nothing
```

A screen that reads a flag on every render would otherwise send an event each time, so the
reporter skips an exposure equal to the last one it tracked for the same key and targeting key. A
new value, reason or kind, or another subject reading it, is tracked again. A value that is NaN
counts as equal to itself.

`import ExperimentationService` leaves the module out, so an app that doesn't use Traffluent never
builds it.

## Consent and sessions

The reporter remembers what it tracked for as long as it and its copies last, unless it's told
when to forget. Give it the consent your tracker gates by, and make it with the tracker's sessions
so each session gets its own exposures:

```swift
let consent = Consent([FlagExposed.consentCategory: .denied])
let reporter = TrackerExposureReporter(consent: consent) { sessionChanges in
    Tracker(consent: consent, enrichers: [.sessions(), sessionChanges])
}
let client = FlagClient(
    vendor: StaticVendor(["new-checkout": .bool(true)]),
    reporter: reporter
)

client.value(of: FeatureFlag("new-checkout", default: false))  // true, and the tracker drops flag_exposed
consent.grant(FlagExposed.consentCategory)
client.value(of: FeatureFlag("new-checkout", default: false))  // true, and tracks flag_exposed again
```

- Consent: an exposure tracked while the category wasn't granted was dropped or held, so the
  first equal read after the grant tracks it again. A held one that the grant delivers can then
  arrive twice.
- Sessions: the tracker hands `sessionChanges` each record after `.sessions()` has put it in
  a session, and the reporter forgets everything once a record of a new session comes. That
  happens when the tracker's worker reaches the new session's first event, so a read made just
  before then is skipped, and one made just after the forgetting is tracked again.

This initializer builds the tracker itself, so deliver from `reporter.tracker`.

A server tracks for many people, through a tracker that lasts as long as the process. Make one
reporter for each request or each user there, with `TrackerExposureReporter(tracker:consent:)`. One
reporter for the whole process would skip a later request's reads and keep an exposure for every
subject it ever saw.

## What the event carries

``/FeatureFlagsTraffluent/FlagExposed`` is recorded as `flag_exposed`, with these properties:

| Property | Holds |
|---|---|
| `key` | The flag's or experiment's key |
| `value` | The value read, written as the JSON it reads as |
| `reason` | `circuit_breaker`, `override`, `locked`, `resolved`, `default` or `error` |
| `vendor` | The vendor that answered, for `resolved` |
| `errorCode` | `vendor_not_ready`, `vendor_failure` or `type_mismatch`, for `error` |
| `kind` | `flag` or `experiment` |
| `targetingKey` | The subject's targeting key, or nothing for an anonymous one |

A targeting key identifies a person across sessions. So the event holds it as Traffluent's
`Sensitive`, which a destination that redacts sensitive values leaves out, and the event has a
consent category of its own, `experiments` (`FlagExposed.consentCategory`), rather than
`analytics`. A tracker given a consent tracks exposures only once your app grants that category,
so ask for it in your consent prompt and grant it apart from analytics.

Every record's source location is the reporter's call to the tracker, not the line in your app
that read the flag. Destinations that send source locations can leave them out with Traffluent's
`droppingCallSite()`.
