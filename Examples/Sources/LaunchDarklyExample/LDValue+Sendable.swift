#if canImport(LaunchDarkly)
import LaunchDarkly

// The SDK marks none of its types Sendable. LDValue is an enum of Bools, Doubles, Strings and
// arrays and dictionaries of itself; LDContext a struct of those, Strings, a Set of Reference
// structs and arrays of itself; AutoEnvAttributes and IdentifyResult plain enums. None holds a
// reference, so sharing them is safe; @unchecked because a conformance outside the type's module
// can't be checked. Delete these when the SDK declares them.
extension LDValue: @retroactive @unchecked Sendable {}
extension LDContext: @retroactive @unchecked Sendable {}
extension AutoEnvAttributes: @retroactive @unchecked Sendable {}
extension IdentifyResult: @retroactive @unchecked Sendable {}
#endif
