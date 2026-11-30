import Afluent
import FeatureFlags

/// A vendor for tests: it answers from values a test sets and changes, and, inside a test that
/// carries the `.flagValues(_:)` trait, from the values that trait pins first.
///
/// Hand the code under test a `FlagClient` of one `TestVendor`, even one shared
/// by every test: a test's pinned values reach only that test, so tests that pin different values
/// run in parallel.
///
/// ```swift
/// let vendor = TestVendor(["new-checkout": .bool(false)])
/// let client = FlagClient(vendor: vendor)
/// vendor.updateValue(.bool(true), forKey: "new-checkout")
/// ```
public final class TestVendor: Vendor {
    // StaticVendor already holds values that change and reports their keys; a TestVendor adds the
    // test's pinned values in front of it, so it wraps one rather than repeating its storage.
    private let values: StaticVendor

    /// The name evaluations give as the source of the vendor's answers.
    public let name: String

    /// The key of each flag whose value is updated or removed, from when an iterator is made.
    ///
    /// Pinned values don't change during a test, so no key is reported for them.
    public var changes: AnyAsyncSequence<String> {
        values.changes
    }

    /// A vendor answering with `values` wherever the test has pinned none.
    ///
    /// - Parameters:
    ///   - values: The value of each flag, by key.
    ///   - name: The name evaluations give as the source of the vendor's answers.
    public init(_ values: [String: FlagValue] = [:], name: String = "TestVendor") {
        self.values = StaticVendor(values, name: name)
        self.name = name
    }

    /// The value the current test pins for `key`, else the value the vendor holds, else `nil`.
    ///
    /// - Complexity: O(1) on average.
    public func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        PinnedFlagValues.current[key] ?? values.resolve(key, in: context)
    }

    /// Answers `value` for `key` from now on, wherever the test pins no value for `key`, and
    /// reports `key` through ``changes``.
    ///
    /// - Parameters:
    ///   - value: The flag's new value.
    ///   - key: The flag's key.
    /// - Returns: The value `key` had, or `nil` when it had none.
    @discardableResult
    public func updateValue(_ value: FlagValue, forKey key: String) -> FlagValue? {
        values.updateValue(value, forKey: key)
    }

    /// Answers `nil` for `key` from now on, wherever the test pins no value for `key`, and
    /// reports `key` through ``changes``.
    ///
    /// - Parameter key: The flag's key.
    /// - Returns: The value `key` had, or `nil` when it had none.
    @discardableResult
    public func removeValue(forKey key: String) -> FlagValue? {
        values.removeValue(forKey: key)
    }
}
