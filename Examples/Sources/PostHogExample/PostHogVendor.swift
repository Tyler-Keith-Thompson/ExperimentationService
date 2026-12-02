#if canImport(PostHog)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation

// A class, as the other example vendors are: every holder of the vendor sees one SDK instance. It
// keeps no copy of the flags; `resolve` reads the SDK's, and `changes` is the service's, fed by the
// SDK's flag listener. The SDK retries a failed request on its own timer, so the vendor owns no
// clock.
//
// Payloads are read through the vendor rather than carried in FlagValue: a vendor answers each key
// with one value, and FlagClient's overrides, locks and circuit breakers act on that value alone,
// so a payload beside it would skip them without saying so. A payload is PostHog's, read where the
// app holds the PostHog vendor.

/// A vendor that answers from PostHog's feature flags, through PostHog's Swift SDK.
///
/// PostHog's client SDKs evaluate every flag for one person at a time, so the vendor answers from
/// the SDK's flags and ignores the context `resolve` is given; ``start(for:)`` sets the person and
/// loads their flags.
///
/// ```swift
/// let vendor = PostHogVendor(configuration: try PostHogConfiguration(
///     projectToken: settings.postHogProjectToken,
///     host: settings.postHogHost
/// ))
/// let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
/// try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
/// ```
///
/// A multivariate flag answers with its variant's key, for an ``Experiment`` whose variants are
/// named as PostHog's are; any other flag answers with whether it is enabled. A flag the SDK
/// doesn't have answers `nil`, so the client asks its next vendor. Read a flag's JSON payload with
/// ``payload(of:as:)``.
///
/// Until a start's load succeeds, and after a failed one while the SDK holds no flags, resolving
/// throws `VendorError`, so a `FlagClient` gives the flag its default value with an error reason;
/// ``status`` says why.
///
/// The vendor makes an SDK instance of its own (`PostHogSDK.with`), with nothing captured on its
/// own initiative, and closes it when released; it never touches `PostHogSDK.shared`. The SDK
/// keeps one store on disk per project token, so make one vendor per token, and don't identify
/// people through another instance for the same token.
public final class PostHogVendor: Vendor {
    @ConstructorInjected(Container.postHogService) private var service: any PostHogService
    private let configuration: PostHogConfiguration

    /// The name evaluations give as the source of the vendor's answers.
    public let name: String

    /// Where the vendor's flags stand after its latest ``start(for:)``.
    public var status: Status {
        service.status
    }

    /// The key of each flag whose value or payload a load adds, changes or removes, sorted within
    /// one load, from when an iterator is made. It ends when the vendor is released.
    public var changes: AnyAsyncSequence<String> {
        service.changes
    }

    /// A vendor for the PostHog project `configuration` names, reading the SDK through the
    /// service `Container.postHogService` gives.
    ///
    /// Resolving throws `VendorError` until a load succeeds: run ``start(for:)``.
    ///
    /// - Parameters:
    ///   - configuration: The PostHog project, and where PostHog is.
    ///   - name: The name evaluations give as the source of the vendor's answers.
    public init(configuration: PostHogConfiguration, name: String = "PostHogVendor") {
        self.configuration = configuration
        self.name = name
    }

    /// The flag `key`'s value for the person of the last ``start(for:)``: a multivariate flag's
    /// variant as text, any other flag as whether it is enabled; `nil` when the SDK has no such
    /// flag.
    ///
    /// The SDK captures a `$feature_flag_called` event for the read, which PostHog's experiments
    /// count as exposure. The vendor evaluates for the person of its last start, so `context` is
    /// ignored.
    ///
    /// - Throws: `VendorError.notReady` when ``status`` is ``Status/notLoaded``, and
    ///   `VendorError.failed` when it is ``Status/failed(_:)``.
    /// - Complexity: O(*n*) in the size of the flag's payload, which the SDK reads with it.
    public func resolve(_ key: String, in context: EvaluationContext) throws(VendorError) -> FlagValue? {
        switch service.status {
        case .notLoaded:
            throw .notReady
        case .failed:
            throw .failed
        case .ready, .stale:
            return service.value(forKey: key)
        }
    }

    /// The flag `key`'s JSON payload as `type`, for the person of the last ``start(for:)``.
    ///
    /// A `Decodable` type reads it as it reads a flag's value, by declaring
    /// `FlagValueConvertible`:
    ///
    /// ```swift
    /// struct Banner: Codable, FlagValueConvertible { let title: String }
    /// let banner = try vendor.payload(of: "spring-banner", as: Banner.self)
    /// ```
    ///
    /// Reading a payload captures no `$feature_flag_called` event.
    ///
    /// - Parameters:
    ///   - key: The flag's key.
    ///   - type: The type to read the payload as.
    /// - Returns: The payload, or `nil` when the flag has none, the SDK has no such flag, or
    ///   resolving would throw (see ``status``).
    /// - Throws: `TypeMismatch` when the payload isn't of a shape `type` holds.
    /// - Complexity: O(*n*) in the size of the payload.
    public func payload<Payload: FlagValueConvertible>(of key: String, as type: Payload.Type) throws(TypeMismatch) -> Payload? {
        switch service.status {
        case .notLoaded, .failed:
            return nil
        case .ready, .stale:
            return try service.payload(forKey: key).map { flagValue throws(TypeMismatch) in try Payload(flagValue: flagValue) }
        }
    }

    /// A unit of work that sets the person the SDK evaluates flags for, then loads their flags.
    ///
    /// The context's targeting key is PostHog's distinct ID; with none, the person is anonymous.
    /// Switching from one identified person to another resets the SDK to a new anonymous person
    /// first, as PostHog's docs say for a log-out, so flags answer `nil`, then from the anonymous
    /// person's load, until the new person's lands. Before the work ends, ``changes`` sends the key
    /// of every flag held before the switch or after the load. Each attribute is a person property for flags, sent with
    /// the flags request only, a null one left out. Run it again to switch context. Nothing
    /// changes until the work runs.
    ///
    /// - Parameter context: Who and what flags are evaluated for.
    /// - Returns: The work. It ends when the flags have loaded, and throws ``Failure`` when the
    ///   load fails, which ``status`` reports too, or ``Failure/invalidContext`` for a blank
    ///   targeting key, which changes nothing.
    public func start(for context: EvaluationContext) -> some AsynchronousUnitOfWork<Void> {
        let service = service
        let configuration = configuration
        // Left untyped on purpose: Swift 6.4.2 corrupts the error of a `throws(Failure)` closure
        // converted to DeferredTask's untyped `async throws` closure, and crashes compiling it at
        // -O (ES2-32 has the repro). Inferred untyped, the getter's Failure arrives intact.
        return DeferredTask { try context.distinctId }
            .flatMap { distinctId in
                // flatMap needs a concrete unit of work, and `any AsynchronousUnitOfWork` isn't one:
                // erasing wraps it in AnyAsynchronousUnitOfWork.
                service.identify(distinctId: distinctId, personProperties: context.personProperties, configuration: configuration)
                    .eraseToAnyUnitOfWork()
            }
    }
}

extension EvaluationContext {
    /// The targeting key as PostHog's distinct ID, `nil` for an anonymous person.
    ///
    /// - Throws: ``PostHogVendor/Failure/invalidContext`` for a key that is empty or only
    ///   whitespace, which the SDK ignores.
    fileprivate var distinctId: String? {
        get throws(PostHogVendor.Failure) {
            guard let targetingKey else {
                return nil
            }
            guard !targetingKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw .invalidContext
            }
            return targetingKey
        }
    }

    /// The attributes as person properties for flags, nulls left out.
    fileprivate var personProperties: [String: FlagValue] {
        attributes.filter { $0.value != .null }
    }
}
#endif
