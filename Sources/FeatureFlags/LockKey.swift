/// What a ``LockStore`` keeps a lock under: the flag's key, and the targeting key of the context
/// the flag was locked for.
///
/// Each subject a client evaluates for keeps locks of its own, so one user's lock never pins
/// another's value. Every context without a targeting key shares one set of locks, the anonymous
/// subject's.
///
/// ```swift
/// let key = LockKey(flagKey: "checkout-layout", targetingKey: "user-42")
/// client.locks.value(for: key)
/// ```
public struct LockKey: Hashable, Sendable {
    /// The flag's key.
    public var flagKey: String
    /// The targeting key of the context the flag was locked for, or `nil` for the anonymous
    /// subject.
    public var targetingKey: String?

    /// The key of the lock on the flag `flagKey` for the subject `targetingKey`.
    ///
    /// - Parameters:
    ///   - flagKey: The flag's key.
    ///   - targetingKey: The targeting key of the context the flag is locked for, or `nil` for
    ///     the anonymous subject.
    public init(flagKey: String, targetingKey: String? = nil) {
        self.flagKey = flagKey
        self.targetingKey = targetingKey
    }
}
