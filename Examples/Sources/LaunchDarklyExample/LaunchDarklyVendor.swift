#if canImport(LaunchDarkly)
import Afluent
import DependencyInjection
import FeatureFlags
import Foundation
import LaunchDarkly

// A class, as UnleashVendor is: every holder of the vendor sees one SDK client. It keeps no copy of
// the flags; `resolve` reads the SDK's, and `changes` is the service's, fed by the SDK's flag
// observer. The SDK streams, reconnects and backs off on its own timers, so the vendor owns no clock.

/// A vendor that answers from LaunchDarkly, through LaunchDarkly's Swift SDK.
///
/// LaunchDarkly's client-side SDK evaluates every flag for one context at a time, so the vendor
/// answers from the SDK's flags and ignores the context `resolve` is given; ``start(for:)`` sets
/// the context and starts the SDK streaming.
///
/// ```swift
/// let vendor = LaunchDarklyVendor(configuration: try LaunchDarklyConfiguration(
///     mobileKey: settings.launchDarklyMobileKey
/// ))
/// let client = FlagClient(vendors: [vendor, StaticVendor(bundledDefaults)])
/// try await vendor.start(for: EvaluationContext(targetingKey: user.id)).execute()
/// ```
///
/// A flag answers with its JSON value: a Boolean, text, a number (whole numbers as
/// ``FlagValue/int(_:)``), a list or a structure. A flag the SDK doesn't have, or whose value is
/// null, answers `nil`, so the client asks its next vendor.
///
/// The SDK keeps one client per process, so make one vendor per process. A second vendor's start
/// doesn't start another client: it switches the first's to its own context, for both vendors.
/// Releasing the vendor whose start started the client closes it, and the others keep the flags
/// they had until their next start starts it again; releasing any other vendor leaves it running.
public final class LaunchDarklyVendor: Vendor {
    @ConstructorInjected(Container.launchDarklyService) private var service: any LaunchDarklyService
    private let configuration: LaunchDarklyConfiguration

    /// The name evaluations give as the source of the vendor's answers.
    public let name: String

    /// The key of each flag whose value changes after ``start(for:)`` ends, sorted within one
    /// update, from when an iterator is made. It ends when the vendor is released.
    public var changes: AnyAsyncSequence<String> {
        service.changes
    }

    /// A vendor for the LaunchDarkly environment `configuration` names, reading the SDK's client
    /// through the service `Container.launchDarklyService` gives.
    ///
    /// It answers `nil` for every key until the SDK has flags: run ``start(for:)``.
    ///
    /// - Parameters:
    ///   - configuration: The LaunchDarkly environment, and how long starting waits.
    ///   - name: The name evaluations give as the source of the vendor's answers.
    public init(configuration: LaunchDarklyConfiguration, name: String = "LaunchDarklyVendor") {
        self.configuration = configuration
        self.name = name
    }

    /// The flag `key`'s value for the context of the last ``start(for:)``, or `nil` when the SDK
    /// has no such flag or its value is null.
    ///
    /// The SDK records an evaluation for LaunchDarkly's analytics, as its own variation methods do.
    /// The vendor evaluates for the context of its last start, so `context` is ignored.
    ///
    /// - Complexity: O(*n*) in the size of the flag's value, to convert it.
    public func resolve(_ key: String, in context: EvaluationContext) -> FlagValue? {
        service.variation(forKey: key).flagValue
    }

    /// A unit of work that sets the context the SDK evaluates flags for, starting the SDK the first
    /// time, and ends when the context's flags have arrived.
    ///
    /// The context becomes a LaunchDarkly context as LaunchDarkly's OpenFeature providers convert
    /// one: the targeting key is its key (else a `key` attribute; with neither, the SDK generates
    /// one and marks the context anonymous). A `kind` attribute names its kind, `user` by default;
    /// `name` and `anonymous` attributes set those; a `privateAttributes` list names attributes to
    /// keep out of analytics events. Every other attribute is a custom attribute, a null one left
    /// out. Run it again to switch context. Nothing changes until the work runs.
    ///
    /// - Parameter context: Who and what flags are evaluated for.
    /// - Returns: The work. It throws the SDK's `ContextBuilderError` when the context has no valid
    ///   kind (an empty key, or a kind such as `multi`), and ``LaunchDarklyStartError`` when the
    ///   flags don't arrive, though the SDK keeps trying.
    public func start(for context: EvaluationContext) -> some AsynchronousUnitOfWork<Void> {
        let service = service
        let configuration = configuration
        return DeferredTask { try context.ldContext() }
            .flatMap { ldContext in
                service.identify(ldContext, configuration: configuration).eraseToAnyUnitOfWork()
            }
    }
}

extension EvaluationContext {
    /// The context as LaunchDarkly's, with the attribute names LaunchDarkly's OpenFeature providers
    /// give meaning to.
    fileprivate func ldContext() throws(ContextBuilderError) -> LDContext {
        var builder = key.map { LDContextBuilder(key: $0) } ?? LDContextBuilder()
        // Sorted, so the outcome doesn't depend on the dictionary's order.
        for (name, value) in attributes.sorted(by: { $0.key < $1.key }) where name != "key" {
            if name == "privateAttributes" {
                for reference in value.privateAttributeReferences {
                    builder.addPrivateAttribute(reference)
                }
            } else {
                // `kind`, `name` and `anonymous` of the wrong type are refused, and left unset.
                builder.trySetValue(name, value.ldValue)
            }
        }
        switch builder.build() {
        case .success(let context):
            return context
        case .failure(let error):
            throw error
        }
    }

    /// The targeting key, else a `key` attribute's text.
    private var key: String? {
        if let targetingKey {
            return targetingKey
        }
        if case .string(let key)? = attributes["key"] {
            return key
        }
        return nil
    }
}

extension FlagValue {
    /// The value as LaunchDarkly's, whose numbers are all Doubles.
    fileprivate var ldValue: LDValue {
        switch self {
        case .bool(let value): .bool(value)
        case .int(let value): .number(Double(value))
        case .double(let value): .number(value)
        case .string(let value): .string(value)
        case .list(let values): .array(values.map(\.ldValue))
        case .structure(let values): .object(values.mapValues(\.ldValue))
        case .null: .null
        }
    }

    /// The references a `privateAttributes` list names: each text in it, anything else skipped.
    fileprivate var privateAttributeReferences: [Reference] {
        guard case .list(let values) = self else {
            return []
        }
        return values.compactMap { value in
            guard case .string(let reference) = value else {
                return nil
            }
            return Reference(reference)
        }
    }
}

extension LDValue {
    /// The answer a vendor gives for a flag with this value: `nil` for null, as the SDK serves a
    /// null flag's default; a whole number that fits an `Int` as one, as JSON decoding does.
    fileprivate var flagValue: FlagValue? {
        switch self {
        case .null:
            return nil
        case .bool(let value):
            return .bool(value)
        case .number(let value):
            return Int(exactly: value).map(FlagValue.int) ?? .double(value)
        case .string(let value):
            return .string(value)
        case .array(let values):
            return .list(values.map(\.nestedFlagValue))
        case .object(let values):
            return .structure(values.mapValues(\.nestedFlagValue))
        }
    }

    /// The value inside a list or structure, where null stays a value.
    private var nestedFlagValue: FlagValue {
        flagValue ?? .null
    }
}
#endif
