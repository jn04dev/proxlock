import Foundation

/// Pure-Swift classification of a read-only encrypted GATT characteristic probe (`1805/2A2B`
/// Current Time or `180F/2A19` Battery Level) used to check whether macOS holds an encrypted
/// OS Bluetooth bond for the user's selected target device.
public enum BleBondProbeOutcome: Equatable, Sendable {
    case succeeded
    case authRejected
    case peerRemovedPairing
    case encryptionTimedOut
    case unsupportedOrOtherError
}

/// Deterministic decision returned by `BleBondVerificationPolicy.evaluate`.
public enum BleBondVerificationDecision: Equatable, Sendable {
    case verifiedPaired
    case unbondedClearPersisted
    case tryFallbackCharacteristic
    case transientUnverified(preservePersistedBond: Bool, message: String)
}

/// Deterministic OS-bond verification policy kept in `ProxLockCore` so all corroboration,
/// bond-retention, and fallback invariants are unit-tested without CoreBluetooth/IOBluetooth
/// runtime dependencies.
public enum BleBondVerificationPolicy {
    public static func isAppleMobileModelIdentifier(_ modelIdentifier: String?) -> Bool {
        guard let raw = modelIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return false
        }
        return raw.hasPrefix("iphone") || raw.hasPrefix("watch") || raw.hasPrefix("ipad")
    }

    public static func evaluate(
        outcome: BleBondProbeOutcome,
        isCurrentTimeCharacteristic: Bool,
        isConfirmedAppleMobileDevice: Bool,
        hasIndependentOSPairedMatch: Bool,
        hasFallbackCharacteristic: Bool,
        wasPreviouslyBonded: Bool
    ) -> BleBondVerificationDecision {
        switch outcome {
        case .succeeded:
            // Never persist a permanent bond from a plain public Battery read on an unverified
            // peripheral. Require either independent macOS IOBluetooth paired-device corroboration
            // OR an encryption-gated Current Time (1805/2A2B) read on confirmed Apple mobile
            // hardware (GATT 180A/2A24 iPhone/Watch/iPad).
            if hasIndependentOSPairedMatch || (isCurrentTimeCharacteristic && isConfirmedAppleMobileDevice) {
                return .verifiedPaired
            }
            return .transientUnverified(
                preservePersistedBond: wasPreviouslyBonded,
                message: "Could not independently confirm a permanent OS bond. Pair in macOS Bluetooth Settings or use the same Apple Account."
            )

        case .peerRemovedPairing, .authRejected:
            return .unbondedClearPersisted

        case .encryptionTimedOut:
            return .transientUnverified(
                preservePersistedBond: wasPreviouslyBonded,
                message: "Could not verify Bluetooth pairing right now. Keep your iPhone nearby and click Refresh."
            )

        case .unsupportedOrOtherError:
            if hasFallbackCharacteristic && hasIndependentOSPairedMatch {
                return .tryFallbackCharacteristic
            }
            return .transientUnverified(
                preservePersistedBond: wasPreviouslyBonded,
                message: "Could not confirm a permanent Bluetooth ID. Pair in macOS Bluetooth Settings or use the same Apple Account."
            )
        }
    }
}
