/// A named switch whose only job is to shut a feature off while it misbehaves.
///
/// A flag guarded by a breaker (``FeatureFlag/guarded(by:whenTripped:)``) has the off value it
/// was guarded with while the breaker is tripped, whatever its override, its lock or the vendor
/// says, for reason ``FlagEvaluation/Reason/circuitBreaker``. Several sources can trip a breaker,
/// and it stays tripped until each of them has reset it:
///
/// - App code, through ``FlagClient/trip(_:by:)`` and ``FlagClient/reset(_:by:)``.
/// - A person, such as through a debug menu, with the ``Source/override`` source.
/// - A remote vendor's Boolean flag named by ``vendorKey``, while the client's vendors answer
///   `true` for it.
/// - A health check that ``FlagClient/monitor(_:every:clock:healthCheck:)`` runs on a schedule,
///   while it fails.
///
/// ```swift
/// let payments = CircuitBreaker("payments", vendorKey: "payments-kill-switch")
/// let newCheckout = FeatureFlag("new-checkout", default: false)
///     .guarded(by: payments, whenTripped: false)
/// client.trip(payments)
/// client.value(of: newCheckout)  // false
/// ```
public struct CircuitBreaker: Hashable, Sendable {
    /// What can trip a breaker.
    public enum Source: Hashable, Sendable, CaseIterable {
        /// App code tripped the breaker, through ``FlagClient/trip(_:by:)``; the default source.
        case code
        /// A person tripped the breaker by hand, such as through a debug menu, over what the app
        /// and its services say.
        case override
        /// A vendor answered `true` for the breaker's ``CircuitBreaker/vendorKey``. A client works
        /// this source out from its vendors each time it reads the breaker's state, so only the
        /// vendor's answer changing to anything but `true` ends that trip. A store keeps a trip by
        /// this source like any other, until a reset by it.
        case vendor
        /// A health check failed, and the next one to pass resets it
        /// (``FlagClient/monitor(_:every:clock:healthCheck:)``).
        case healthCheck
    }

    /// Whether a breaker shuts off what it guards, and what tripped it.
    public enum State: Hashable, Sendable {
        /// The breaker lets the flags it guards resolve as usual.
        case reset
        /// The breaker shuts off what it guards: each flag has the off value it was guarded with.
        /// The set holds every source that tripped it and hasn't reset it yet, and is never empty.
        case tripped(Set<Source>)
    }

    /// The name the breaker's state is kept under in a ``CircuitBreakerStore``.
    public let name: String
    /// The key of a Boolean flag that trips the breaker while a client's vendors answer `true` for
    /// it, or `nil` when no vendor flag trips it.
    ///
    /// Only the vendors are asked, in priority order, and the first Boolean answer decides: no
    /// override, lock or breaker stands in for it. An answer of another type, no answer and a
    /// vendor that throws pass the key to the next vendor, and with no Boolean answer at all the
    /// vendor flag leaves the breaker as its other sources have it.
    public let vendorKey: String?

    /// A breaker known as `name`, tripped by the vendor flag `vendorKey` when there is one.
    ///
    /// - Parameters:
    ///   - name: The name the breaker's state is kept under.
    ///   - vendorKey: The key of a Boolean vendor flag that trips the breaker while it is `true`,
    ///     or `nil` for none.
    public init(_ name: String, vendorKey: String? = nil) {
        self.name = name
        self.vendorKey = vendorKey
    }
}

extension CircuitBreaker.State {
    /// Tripped by `sources`, or reset when there are none.
    init(sources: Set<CircuitBreaker.Source>) {
        self = sources.isEmpty ? .reset : .tripped(sources)
    }

    /// The sources that have the breaker tripped: the empty set when it is reset.
    ///
    /// ```swift
    /// client.state(of: payments).sources.contains(.override)  // whether a person tripped it
    /// ```
    public var sources: Set<CircuitBreaker.Source> {
        guard case .tripped(let sources) = self else {
            return []
        }
        return sources
    }
}
