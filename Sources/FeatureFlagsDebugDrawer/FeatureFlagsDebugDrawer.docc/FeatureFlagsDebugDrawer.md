# ``FeatureFlagsDebugDrawer``

DebugDrawer plugins that show why each flag and experiment has its value, override them, and trip
or reset circuit breakers.

## Overview

``FlagClientProvider`` puts a `FlagClient`'s flags and experiments in DebugDrawer's Feature Flags
plugin, and ``CircuitBreakersPlugin`` lists its circuit breakers. Each lists what the app registers
through LinkerSets, or a list it's given. The module is for Apple platforms; elsewhere it builds
empty.

## Topics

### Guides

- <doc:ShowingFlagsInDebugDrawer>

### Flags and experiments

- ``FlagClientProvider``

### Circuit breakers

- ``CircuitBreakersPlugin``
