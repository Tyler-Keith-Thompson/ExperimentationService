#if canImport(UnleashProxyClientSwift)
import Afluent
import Mockable
import UnleashProxyClientSwift

/// Unleash's Swift SDK as an ``UnleashVendor`` uses it: the toggles its last fetch gave, the
/// names each fetch changed, and the context it fetches for.
///
/// `Container.unleashService` gives one for each vendor. Tests register a mock.
@Mockable
public protocol UnleashService: Sendable {
    /// Each toggle the Frontend API answered with for the current context, by name, from the
    /// last successful fetch; empty before the first.
    var toggles: [String: Toggle] { get }

    /// The name of each toggle a fetch adds, changes or removes, sorted within a fetch, from when
    /// an iterator is made. It ends when the service is released.
    var changes: AnyAsyncSequence<String> { get }

    /// A unit of work that switches the SDK to the context of `userId` and `properties`, then
    /// fetches its toggles and polls them from then on.
    ///
    /// - Parameters:
    ///   - userId: The user Unleash targets and buckets by, or `nil` for an anonymous one.
    ///   - properties: Unleash's context properties, by name.
    ///   - configuration: Where the Frontend API is and how often to poll it, which the first
    ///     update makes the SDK's client with.
    /// - Returns: The work. Nothing changes until it runs; it ends when the first fetch for the
    ///   context does, and throws the SDK's `PollerError` when that fetch fails.
    func updateContext(
        userId: String?,
        properties: [String: String],
        configuration: UnleashConfiguration
    ) -> any AsynchronousUnitOfWork<Void>
}
#endif
