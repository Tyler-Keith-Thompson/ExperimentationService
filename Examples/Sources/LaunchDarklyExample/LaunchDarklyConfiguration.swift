#if canImport(LaunchDarkly)
import Foundation
import LaunchDarkly

/// Which LaunchDarkly environment a ``LaunchDarklyVendor`` reads, and how long starting waits for
/// its flags.
public struct LaunchDarklyConfiguration: Hashable, Sendable {
    /// The environment's mobile key, which LaunchDarkly's client-side endpoints check.
    public let mobileKey: String
    /// How long starting, or switching context, waits for the flags before it throws
    /// ``LaunchDarklyStartError/timedOut``; the SDK keeps trying after that. Always more than zero.
    public let startWaitTime: Duration
    /// Whether the SDK adds the application and device to every context it sends, as
    /// `ld_application` and `ld_device` contexts beside the vendor's.
    public let autoEnvAttributes: AutoEnvAttributes

    /// A configuration for the environment whose mobile key is `mobileKey`.
    ///
    /// - Parameters:
    ///   - mobileKey: The environment's mobile key.
    ///   - startWaitTime: How long starting, or switching context, waits for the flags; more than
    ///     zero, to the attosecond.
    ///   - autoEnvAttributes: Whether the SDK adds the application and device to each context.
    /// - Throws: ``InvalidArgument/emptyMobileKey`` when `mobileKey` is empty, and
    ///   ``InvalidArgument/nonPositiveStartWait`` when `startWaitTime` is zero or less.
    public init(
        mobileKey: String,
        startWaitTime: Duration = .seconds(5),
        autoEnvAttributes: AutoEnvAttributes = .disabled
    ) throws(InvalidArgument) {
        // The SDK sends nothing without a key, and a start then waits out its whole wait time.
        guard !mobileKey.isEmpty else {
            throw .emptyMobileKey
        }
        // The SDK reads a switch of context's wait of zero or less as no wait at all, so the switch
        // would wait for flags that may never come, holding up every start queued behind it.
        guard startWaitTime > .zero else {
            throw .nonPositiveStartWait
        }
        self.mobileKey = mobileKey
        self.startWaitTime = startWaitTime
        self.autoEnvAttributes = autoEnvAttributes
    }

    /// The wait time as the SDK takes it: fractional seconds, more than zero.
    ///
    /// The SDK schedules its timeout with Dispatch at that fraction, so a wait under a second stays
    /// as it is rather than rounding to a whole second.
    var startWaitSeconds: TimeInterval {
        let (seconds, attoseconds) = startWaitTime.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }

    /// The SDK's configuration.
    var ldConfig: LDConfig {
        LDConfig(mobileKey: mobileKey, autoEnvAttributes: autoEnvAttributes)
    }
}
#endif
