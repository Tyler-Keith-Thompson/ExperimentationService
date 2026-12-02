/// The error a ``FlagValueConvertible`` type throws for a ``FlagValue`` of a shape it can't hold, or
/// for a value of its own that no ``FlagValue`` holds.
public struct TypeMismatch: Error, Hashable, Sendable {
    public init() {}
}
