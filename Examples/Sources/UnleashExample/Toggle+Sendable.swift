#if canImport(UnleashProxyClientSwift)
import UnleashProxyClientSwift

// The SDK predates Swift concurrency and marks none of its types Sendable. These three are structs
// whose stored properties are all `let` Strings, Bools and optionals of each other, so sharing
// them is safe; @unchecked because a conformance outside the type's module can't be checked.
// Delete these when the SDK declares them.
extension Toggle: @retroactive @unchecked Sendable {}
extension Variant: @retroactive @unchecked Sendable {}
extension Payload: @retroactive @unchecked Sendable {}
#endif
