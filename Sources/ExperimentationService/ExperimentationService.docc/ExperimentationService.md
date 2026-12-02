# ``ExperimentationService``

Feature flags, A/B tests and experiments behind one typed API, whichever vendor answers.

## Overview

A ``/FeatureFlags/FeatureFlag`` names a key and the value it has when no vendor answers. A
``/FeatureFlags/Vendor`` resolves keys to values, and a ``/FeatureFlags/FlagClient`` asks one or
more vendors in priority order, falling back to the flag's default value when none of them has a
usable answer, so evaluating a flag never throws.

`import ExperimentationService` imports every module. Each module also has its own documentation and can be
imported on its own.

```swift
import ExperimentationService

let newCheckout = FeatureFlag("new-checkout", default: false)
let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
print(client.value(of: newCheckout))  // true
```

## Topics

### Guides

- <doc:GettingStarted>
- <doc:Precedence>
- <doc:LockingInAValue>
- <doc:CircuitBreakers>
- <doc:ComposingVendors>
- <doc:WritingAVendor>
- <doc:ReportingExposures>
- <doc:ServerSideUse>

### Modules

- ``/FeatureFlags``
- ``/JSONVendorModule``
- ``/OFREPVendorModule``
- ``/FeatureFlagsTesting``
- ``/FeatureFlagsDebugDrawer``

### Integrations

- ``/FeatureFlagsTraffluent``
