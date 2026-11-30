/// A feature flag: the key a vendor knows it by, the value it has when no vendor answers, and the
/// circuit breakers that can shut it off.
///
/// ```swift
/// let newCheckout = FeatureFlag("new-checkout", default: false)
///     .guarded(by: CircuitBreaker("payments"), whenTripped: false)
/// ```
public struct FeatureFlag<Value: FlagValueConvertible>: Sendable {
    // A breaker that guards the flag, and the value the flag has while that breaker is tripped.
    struct Guard: Sendable {
        let breaker: CircuitBreaker
        let offValue: Value
    }

    /// The key a vendor resolves.
    public let key: String
    /// The value the flag has when no vendor answers with a value of its type.
    public let defaultValue: Value
    // In the order they were added, which decides whose off value a flag has when several of its
    // breakers are tripped.
    let guards: [Guard]

    /// A flag a vendor knows as `key`, guarded by no circuit breaker.
    ///
    /// - Parameters:
    ///   - key: The key a vendor resolves.
    ///   - defaultValue: The value when no vendor answers with a value of the flag's type.
    public init(_ key: String, default defaultValue: Value) {
        self.init(key: key, defaultValue: defaultValue, guards: [])
    }

    private init(key: String, defaultValue: Value, guards: [Guard]) {
        self.key = key
        self.defaultValue = defaultValue
        self.guards = guards
    }

    /// This flag, also guarded by `breaker`: while `breaker` is tripped, the flag has `offValue`,
    /// whatever its override, its lock or its vendor says.
    ///
    /// A flag may be guarded by several breakers, and any one of them tripped shuts it off. When
    /// several are tripped, the flag has the off value of the one added first.
    ///
    /// ```swift
    /// let newCheckout = FeatureFlag("new-checkout", default: false)
    ///     .guarded(by: CircuitBreaker("payments"), whenTripped: false)
    /// ```
    ///
    /// - Parameters:
    ///   - breaker: The breaker that shuts the flag off.
    ///   - offValue: The flag's value while `breaker` is tripped.
    /// - Returns: A copy of this flag with `breaker` after its other breakers; this flag is
    ///   unchanged.
    public func guarded(by breaker: CircuitBreaker, whenTripped offValue: Value) -> FeatureFlag<Value> {
        FeatureFlag(
            key: key,
            defaultValue: defaultValue,
            guards: guards + [Guard(breaker: breaker, offValue: offValue)]
        )
    }
}

extension FeatureFlag.Guard: Equatable where Value: Equatable {}
extension FeatureFlag.Guard: Hashable where Value: Hashable {}
extension FeatureFlag: Equatable where Value: Equatable {}
extension FeatureFlag: Hashable where Value: Hashable {}
