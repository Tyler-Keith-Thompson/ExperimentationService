#if canImport(SwiftUI)
import LinkerSetsRuntime

// Apps write these numbers themselves, in `@LinkerSetEntry(kind:)`, which takes an integer literal
// alone, so they are internal: each is read as a type this package owns, which keeps another
// client's records of the same number out of the plugins.
extension LinkerSetKind {
    /// Records of `FlagClientProvider.Entry`, `"esfl"`.
    static let flagClientProviderEntries = LinkerSetKind(rawValue: 0x6573_666C)

    /// Records of `CircuitBreaker`, `"escb"`.
    static let circuitBreakers = LinkerSetKind(rawValue: 0x6573_6362)
}
#endif
