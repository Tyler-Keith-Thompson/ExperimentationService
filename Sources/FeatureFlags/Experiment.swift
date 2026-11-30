/// An A/B test or experiment: the key a vendor knows it by, the variants an app defines as a type
/// of its own, and the control variant a subject gets when no vendor assigns one.
///
/// An experiment resolves as a ``FeatureFlag`` does, through the same circuit breakers,
/// overrides, locks and vendor, with its control variant as the flag's default value. A variant
/// type is often an enum backed by strings:
///
/// ```swift
/// enum CheckoutLayout: String, Codable, FlagValueConvertible {
///     case control, singlePage, stepped
/// }
///
/// let checkoutLayout = Experiment("checkout-layout", control: CheckoutLayout.control)
/// ```
public struct Experiment<Variant: FlagValueConvertible>: Sendable {
    /// The flag the experiment resolves through: its key, and the control variant as its default
    /// value. Override or lock the experiment through it.
    public let flag: FeatureFlag<Variant>

    /// An experiment a vendor knows as `key`, assigning `control` when it has no answer.
    ///
    /// - Parameters:
    ///   - key: The key a vendor resolves.
    ///   - control: The variant a subject gets when the vendor has no answer, fails, or answers
    ///     with a variant the type doesn't have.
    public init(_ key: String, control: Variant) {
        self.init(flag: FeatureFlag(key, default: control))
    }

    private init(flag: FeatureFlag<Variant>) {
        self.flag = flag
    }

    /// The key a vendor resolves.
    public var key: String {
        flag.key
    }

    /// The variant a subject gets when no vendor assigns one, or a breaker guarding the
    /// experiment is tripped.
    public var control: Variant {
        flag.defaultValue
    }

    /// This experiment, also guarded by `breaker`: while `breaker` is tripped, every subject gets
    /// the control variant, whatever the experiment's override, lock or vendor says.
    ///
    /// - Parameter breaker: The breaker that shuts the experiment off.
    /// - Returns: A copy of this experiment guarded by `breaker` too; this experiment is unchanged.
    public func guarded(by breaker: CircuitBreaker) -> Experiment<Variant> {
        Experiment(flag: flag.guarded(by: breaker, whenTripped: control))
    }
}

extension Experiment: Equatable where Variant: Equatable {}
extension Experiment: Hashable where Variant: Hashable {}
