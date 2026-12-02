# ExperimentationService: triage charter

## What it is
A vendor-agnostic Swift library for feature flags, A/B tests and experiments, for apps and services
on every platform Swift runs on (Apple platforms, Linux, WebAssembly, Android and Windows; D9). App code asks one typed API for a value
and listens to its changes through Afluent, whichever vendor answers behind it. It optimizes for a
small, typed, testable core that no single vendor shapes.

## In scope
- The core: typed flag, A/B test and experiment definitions, evaluation context (user, attributes),
  evaluation results and the reasons for them.
- Reactive listening: every value and every change exposed as Afluent streams.
- FeatureFlag lock-in: a flag that, once a feature starts, keeps returning the value it started with.
- CircuitBreaker: a switch that exists only to shut off a misbehaving thing, and nothing else.
- Overrides: local, layered values above vendor values (debug, tests, QA), with clear precedence.
- Vendor adapters, each its own module, none required by the core; a local/static vendor and a
  testing vendor ship with the package. A vendor with a dedicated Swift SDK gets an example
  adapter in `Examples/` over that SDK, not a module of the package (D1).
- Composing vendors: priority order and fallbacks when one fails or has no answer.
- The DebugDrawer plugin: view, override and reset flags, experiments and circuit breakers in the app.
- Test support for adopters (a fake vendor, a way to pin values in tests), docs and examples.

## Not in scope
- N1. A hosted flag service, dashboard or backend. This is a client library; vendors own the backend.
- N2. Anything one vendor's model dictates in the core (Split "treatments", LaunchDarkly "contexts"
  as core types). The core stays vendor-neutral; vendor terms live in that vendor's module.
- N3. Statistics: significance, experiment analysis, results reporting. Vendors and analytics tools do it.
- N4. General analytics or event tracking. Analytics belongs to Traffluent; here, only exposures,
  through the Traffluent integration in D8.
- N5. General remote configuration, app settings or "tweaks" unrelated to flags or experiments.
  DebugDrawer's Tweaks covers tweaks.
- N6. Code or names taken from the owner's former employer's ExperimentationService module. Concepts
  only; nothing copied, no Zillow identifiers, endpoints or types.
- N7. A CircuitBreaker that does anything besides shut a thing off (gradual rollout, percentage,
  variants). Those are flags or experiments.
- N8. Non-Swift clients (Kotlin, JavaScript, ...). Everything here is Swift.

## Rules a request must fit
- The core module depends on Afluent and the standard library/Foundation only; no vendor SDK and no UI.
- Each vendor is its own module, depending on the core; the umbrella must not force any vendor on adopters.
- Overrides always win over vendor values; a tripped circuit breaker always wins over both.
- Every behaviour is testable without the network: vendors take injected transports and clocks.
- Public API follows AGENTS.md (typed errors, value types, documented symbols, tests for each example).
- The DebugDrawer plugin builds on the public API only; no hooks that exist just for it.

## Belongs elsewhere
- Async/stream primitives missing from Afluent → Afluent.
- DebugDrawer host, plugin protocol or drawer UI bugs → DebugDrawer.
- Analytics events, exposure delivery pipelines → Traffluent.
- Build, CI, Bazel/SwiftPM generator, template machinery → ProjectTemplate.
- Dependency injection container features → DependencyInjection.

## Kinds, labels and Ready
- feature: new behaviour or a new vendor adapter. bug: wrong value, wrong precedence, a crash, a
  stream that misses a change. docs: README, DocC, examples. friction: an API or build step that cost
  an agent time.
- A vendor adapter request names the vendor and which of its APIs it uses.
- Ready: the item says what to build, has acceptance criteria a test or command can show, and does
  not depend on an open question below.

## Decisions
- D1. A vendor with a dedicated Swift SDK (LaunchDarkly, PostHog, Statsig, ConfigCat, Split,
  Unleash) is reached through that SDK, and the project ships an example adapter for it in the
  `Examples/` package (owner: "vendors with dedicated SDKs should just use them; we might only ship
  examples instead of full integrations"), so the published package never depends on a vendor SDK.
  An adapter may be Apple-only when the vendor's SDK is, as most are (owner: "If that's what makes
  sense for that vendor, sure").
  A vendor without one, or an open protocol (OFREP), gets a package module that talks HTTP through
  the owner's RESTService, injected through DependencyInjection, so it builds on Linux and tests
  without the network.
- D2. Precedence, highest first: circuit breaker, override, locked-in value, vendor value, default.
- D3. A locked-in value is held until the feature that locked it ends it (or an override/breaker
  supersedes it), stored through a pluggable store. Locks live in memory only: they don't survive
  a relaunch, so there is no persisted or per-user lock store, and a request for one doesn't
  belong (owner: "no, in-memory only").
- D4. Split is one vendor among many, never the default or the shape of the core (owner: "shouldn't
  be using Split alone").
- D5. OpenFeature's Remote Evaluation Protocol (OFREP) is the first remote vendor, since one adapter
  reaches several backends (flagd, GO Feature Flag, others). OFREPVendorModule stays our own
  module rather than an example adapter over an existing Swift provider (ES2-38, December 2026).
  open-feature/ofrep-swift-client-provider has a README but no package or sources.
  swift-open-feature/swift-ofrep needs swift-open-feature on a branch, which a versioned package
  can't depend on. It also evaluates one flag per request, with no cache, ETag, Retry-After,
  polling or per-context cache. A request to swap in either one is turned down until a provider
  covers those.
- D6. After the first batch (Split, LaunchDarkly, Unleash, PostHog, ConfigCat, Statsig), these
  vendors are wanted, in this order: Firebase Remote Config, Optimizely, Eppo, GrowthBook,
  Amplitude Experiment, Flagsmith, DevCycle (owner: "All those look good"). Each follows D1: an
  example adapter over its Swift SDK where it has one, a package module otherwise. A request for
  one of them belongs here.
- D7. A circuit breaker can be tripped by local code, by an override, by a remote vendor's flag,
  and by itself when a health check fails (owner: "Local, overrides, remote, and itself if a
  healthcheck fails, sure"). A breaker that tripped itself resets itself once its health check
  passes again. A trip from code, an override or a vendor stays until that same source clears it,
  so a passing health check never undoes a deliberate trip. (Rejected: any passing health check
  resets the breaker, which would undo an operator's trip.)
- D8. Exposures (a flag or experiment evaluated for a user) are reported through a Traffluent
  integration module (owner: "Traffluent integration of course"). The core reports exposures
  through a hook of its own and never imports Traffluent. A separate module turns them into typed
  Traffluent events, so an app that doesn't use Traffluent doesn't link it. Delivering the events
  stays Traffluent's job. (Rejected: the hook alone, which leaves every app to write the same
  events.)
- D9. WebAssembly, Android and Windows are supported platforms alongside Apple and Linux (owner:
  "Yes"). The core, the package vendor modules and the testing module build on every one of them;
  only view modules (SwiftUI) and SDK example adapters may be platform-limited (D1). A request to
  add CI or fix a build on one of these platforms belongs here.
- D10. Flags are declared as plain values (`FeatureFlag("key", default:)`), with no declaration
  macro (owner: "If a macro adds something, do that. If it doesn't, don't"). A macro would save
  nothing on a one-line declaration, and deriving the key from the property name would change the
  vendor key whenever someone renames the property. The one thing a macro could add is discovering
  every flag for the DebugDrawer plugin without listing each one; that goes through the owner's
  LinkerSets library rather than a macro of this package's own. A request for a macro that adds
  something real belongs here. (Rejected: `@FeatureFlag` deriving keys from names.)
- D11. Server-side use is a goal alongside apps (owner: "Server side is a goal"): one process
  serves many users, each request evaluating flags in its own `EvaluationContext`. So nothing in
  the core may assume one user per process. Evaluation takes the context as an argument, locks
  (D3) and breakers are safe under concurrent requests, and a remote vendor offers a way to
  answer for many contexts, not only the one it fetched. A request that makes server use work
  or faster belongs here.

## Open questions
