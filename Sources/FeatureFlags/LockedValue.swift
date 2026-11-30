/// The value a flag was locked at, as a ``LockStore`` holds it.
///
/// A flag is locked at the value it has below its override: the vendor's answer, or its default.
/// A store can't know a flag's type, and a default is a value of that type, so the default is
/// kept as ``default`` rather than as a ``FlagValue``.
public enum LockedValue: Hashable, Sendable {
    /// The vendor's answer, which the flag's type held when it was locked.
    case value(FlagValue)
    /// The flag's default value: the vendor had no answer, failed, or answered with a value the
    /// flag's type can't hold.
    case `default`
}
