import FeatureFlags
import Testing

/// A trait that pins flag values for one test, or for every test in a suite: while the test runs,
/// every ``TestVendor`` answers with them first.
///
/// Add it with `.flagValues(_:)`. A test inside a suite that pins values too gets
/// both, its own winning where they name the same key.
public struct FlagValuesTrait: TestTrait, SuiteTrait, TestScoping {
    /// The values pinned, by flag key.
    public let values: [String: FlagValue]

    /// Runs `function` with ``values`` pinned in front of the values already pinned.
    ///
    /// - Throws: What `function` throws.
    public func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let pinned = PinnedFlagValues.current.merging(values, uniquingKeysWith: { _, inner in inner })
        try await PinnedFlagValues.$current.withValue(pinned) {
            try await function()
        }
    }
}

extension Trait where Self == FlagValuesTrait {
    /// Pins `values` for the test or suite it is added to: every ``TestVendor`` answers with them
    /// first while the test runs.
    ///
    /// ```swift
    /// @Test(.flagValues(["new-checkout": .bool(true)]))
    /// func checkoutUsesTheNewFlow() { ... }
    /// ```
    ///
    /// - Parameter values: The values to pin, by flag key.
    /// - Returns: The trait.
    public static func flagValues(_ values: [String: FlagValue]) -> Self {
        FlagValuesTrait(values: values)
    }
}
