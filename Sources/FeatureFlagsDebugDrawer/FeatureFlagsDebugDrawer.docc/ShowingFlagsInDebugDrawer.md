# Showing flags in DebugDrawer

Register flags, experiments and circuit breakers where you declare them, and the drawer's plugins
list every one.

## Overview

A `FlagClient` doesn't keep a list of the flags an app declares, so the plugins can't ask it for
one. Instead you mark each declaration with LinkerSets' `@LinkerSetEntry` macro, and the plugins
find every marked declaration in the modules the app links when they're made. Nobody maintains a
list, and a flag added in any module shows up in the drawer.

The flags themselves stay plain values. What you register is a ``FlagClientProvider/Entry`` for
each flag or experiment, which also says how the drawer titles it, and each `CircuitBreaker` as
it is.

## Register flags, experiments and breakers

Add LinkerSets to each target that registers them, and import it there. A static property or a
global marked `@LinkerSetEntry(kind: 0x6573_666C)` whose value is a ``FlagClientProvider/Entry``
registers a flag or an experiment. One marked `@LinkerSetEntry(kind: 0x6573_6362)` whose value is
a `CircuitBreaker` registers a breaker.

The entries don't have to sit beside the flags. Put them in the app target or in a module that
only debug builds link, and a feature module never has to import the drawer. Breakers need nothing
from the drawer, so you can register them beside the flags in the feature module itself.

```swift
import FeatureFlags
import FeatureFlagsDebugDrawer
import LinkerSets

enum CheckoutLayout: String, Codable, CaseIterable, FlagValueConvertible {
    case control, singlePage
}

enum Checkout {
    static let newCheckout = FeatureFlag("new-checkout", default: false)
    static let layout = Experiment("checkout-layout", control: CheckoutLayout.control)

    @LinkerSetEntry(kind: 0x6573_6362)  // "escb"
    static let payments = CircuitBreaker("payments")
}

extension FlagClientProvider.Entry {
    @LinkerSetEntry(kind: 0x6573_666C)  // "esfl"
    static let newCheckout = Self.flag(Checkout.newCheckout, title: "New checkout")

    @LinkerSetEntry(kind: 0x6573_666C)  // "esfl"
    static let checkoutLayout = Self.experiment(Checkout.layout, title: "Checkout layout")
}
```

Keep the registrations in a file that doesn't import DebugDrawerFeatureFlagsPlugin. That module
has a `FeatureFlag` type of its own, so in a file that imports both, `FeatureFlag` is ambiguous.
If a file has to import both, write `FeatureFlags.FeatureFlag`.

The kind has to be an integer literal, so copy it exactly. A registration with the wrong kind
doesn't fail to build; it just never shows up in the drawer.

`FlagClientProvider.Entry` exists only on Apple platforms. If the module that declares your flags
also builds elsewhere, put the entries under `#if canImport(SwiftUI)`. Registering a breaker needs
only LinkerSets and `FeatureFlags`, so that part builds on every platform LinkerSets supports.
That leaves out Embedded Swift.

## Install the plugins

``FlagClientProvider/init(client:context:)`` and ``CircuitBreakersPlugin/init(client:)`` read the
registrations once, as they're made. Make them at startup and hand them to the drawer. This code
imports DebugDrawerFeatureFlagsPlugin, so keep it out of the file with the registrations, or write
`FeatureFlags.FeatureFlag` there:

```swift
let client = FlagClient(vendor: StaticVendor(["new-checkout": .bool(true)]))
let flags = try FlagClientProvider(client: client)
let breakers = try CircuitBreakersPlugin(client: client)
DebugDrawer.shared.installFeatureFlags(provider: flags)
DebugDrawer.shared.registerGlobal(breakers)
```

The provider lists entries by title (or by key when an entry has no title), ignoring case, and
then by key. The breakers plugin lists breakers by name. Two entries with the same key throw
``FlagClientProvider/DuplicateKey``, and two breakers with the same name throw
``CircuitBreakersPlugin/DuplicateName``.

While the drawer is open, the Feature Flags rows update on their own. The provider's
``FlagClientProvider/changes`` tells the drawer each time a row would show something new, such as
when a vendor finishes loading, or the app sets an override, locks a flag or trips a breaker.

A registration reaches the app only if the linker links the object file it's in. SwiftPM and
Bazel's `swift_library` link every object file of a module, so registrations show up without any
setup. A linker that pulls an archive's members in only on demand drops a file nothing references
by name, and the registrations in it with the file. That happens with:

- a static library from CocoaPods,
- a static XCFramework,
- Bazel's `cc_library` or `objc_library` with `alwayslink = False`, their default.

`-ObjC` doesn't help a file that holds only registrations, since it keeps only members with
Objective-C classes or categories, or Swift types or conformances. Link the library whole
(`-force_load`, `--whole-archive`, or `alwayslink = True` in Bazel).

## List them yourself

``FlagClientProvider/init(client:entries:context:)`` and
``CircuitBreakersPlugin/init(client:breakers:)`` list exactly what you give them, in that order,
and ignore anything registered. Use them to show a subset, or to choose the order yourself.
