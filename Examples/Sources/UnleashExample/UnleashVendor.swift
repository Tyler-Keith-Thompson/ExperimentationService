#if canImport(UnleashProxyClientSwift)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation
import UnleashProxyClientSwift

// A class, as OFREPVendor is: every holder of the vendor sees one SDK client and its fetches. It
// keeps no copy of the toggles; `resolve` reads the SDK's, and `changes` is the service's, which
// diffs each fetch as it stores it. The SDK polls on its own timer, so the vendor owns no clock.

/// A vendor that answers from Unleash's Frontend API, through Unleash's Swift SDK.
///
/// The Frontend API evaluates every toggle for one context at a time, so the vendor answers from
/// the SDK's last fetch and ignores the context `resolve` is given; ``start(for:)`` sets the
/// context and starts the SDK fetching and polling.
///
/// ```swift
/// let vendor = UnleashVendor(configuration: try UnleashConfiguration(
///     frontendURL: settings.unleashFrontendURL,
///     clientKey: settings.unleashFrontendToken
/// ))
/// let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
/// try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
/// ```
///
/// A toggle with an enabled variant answers with the variant's name, for an ``Experiment`` whose
/// variants are named as Unleash's are. Any other toggle answers with whether it is enabled. A
/// toggle the last fetch didn't give answers `nil`, so the client asks its next vendor. The
/// Frontend API leaves disabled toggles out, so those read as unknown too.
public final class UnleashVendor: Vendor {
    @ConstructorInjected(Container.unleashService) private var service: any UnleashService
    private let configuration: UnleashConfiguration

    /// The name evaluations give as the source of the vendor's answers.
    public let name: String

    /// The name of each toggle a fetch adds, changes or removes, sorted within a fetch, from when
    /// an iterator is made. It ends when the vendor is released.
    public var changes: AnyAsyncSequence<String> {
        service.changes
    }

    /// A vendor for the Frontend API `configuration` names, reading the SDK's client through the
    /// service `Container.unleashService` gives.
    ///
    /// It answers `nil` for every key until a fetch succeeds: run ``start(for:)``.
    ///
    /// - Parameters:
    ///   - configuration: Where the Frontend API is, and how often to poll it.
    ///   - name: The name evaluations give as the source of the vendor's answers.
    public init(configuration: UnleashConfiguration, name: String = "UnleashVendor") {
        self.configuration = configuration
        self.name = name
    }

    /// The toggle `key`'s answer from the SDK's last fetch: its enabled variant's name, else
    /// whether it is enabled; `nil` when the fetch didn't give it.
    ///
    /// The vendor evaluates for the context of its last ``start(for:)``, so `context` is ignored.
    ///
    /// - Complexity: O(1) on average.
    public func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        service.toggles[key]?.flagValue
    }

    /// A unit of work that sets the context the SDK fetches toggles for, then fetches them and
    /// polls them from then on.
    ///
    /// The context's targeting key is Unleash's `userId`. Each attribute is a property: text as it
    /// is, any other value as its JSON (`true`, `3`, `["a","b"]`), and a null left out. Run it
    /// again to switch context. Nothing changes until the work runs.
    ///
    /// - Parameter context: Who and what toggles are evaluated for.
    /// - Returns: The work. It ends when the first fetch for `context` does, and throws the SDK's
    ///   `PollerError` when that fetch fails, though the SDK keeps polling.
    public func start(for context: EvaluationContext) -> some AsynchronousUnitOfWork<Void> {
        let service = service
        let configuration = configuration
        return DeferredTask { context.unleashProperties }
            .flatMap { properties in
                service.updateContext(userId: context.targetingKey, properties: properties, configuration: configuration)
                    .eraseToAnyUnitOfWork()
            }
    }
}

extension Toggle {
    /// The answer a vendor gives for the toggle.
    fileprivate var flagValue: FlagValue {
        if let variant, variant.enabled {
            return .string(variant.name)
        }
        return .bool(enabled)
    }
}

extension EvaluationContext {
    /// The attributes as Unleash's string-valued context properties.
    fileprivate var unleashProperties: [String: String] {
        attributes.compactMapValues(\.unleashProperty)
    }
}

extension FlagValue {
    /// The value as an Unleash context property: text as it is, `nil` for null, anything else as
    /// its JSON, or `nil` when it has none (a non-finite number).
    fileprivate var unleashProperty: String? {
        switch self {
        case .string(let text):
            return text
        case .null:
            return nil
        default:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) }
        }
    }
}
#endif
