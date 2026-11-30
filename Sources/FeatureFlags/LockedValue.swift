/// The value a flag was locked at, as a ``LockStore`` holds it.
///
/// A flag is locked at the value it has below its override: the first vendor answer its type
/// holds, or its default. A store can't know a flag's type, and a default is a value of that type, so the default is
/// kept as ``default`` rather than as a ``FlagValue``.
public enum LockedValue: Hashable, Sendable {
    /// A vendor's answer, which the flag's type held when it was locked.
    case value(FlagValue)
    /// The flag's default value: no vendor had an answer the flag's type can hold.
    case `default`
}
