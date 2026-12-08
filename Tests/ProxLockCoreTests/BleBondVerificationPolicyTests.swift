import Foundation
import Testing
@testable import ProxLockCore

@Suite("BleBondVerificationPolicy")
struct BleBondVerificationPolicyTests {
    @Test("Identifies Apple mobile GATT model identifiers strictly")
    func identifiesAppleMobileModels() {
        #expect(BleBondVerificationPolicy.isAppleMobileModelIdentifier("iPhone13,4"))
        #expect(BleBondVerificationPolicy.isAppleMobileModelIdentifier("Watch7,5"))
        #expect(BleBondVerificationPolicy.isAppleMobileModelIdentifier("iPad16,3"))
        #expect(!BleBondVerificationPolicy.isAppleMobileModelIdentifier("Mac16,10"))
        #expect(!BleBondVerificationPolicy.isAppleMobileModelIdentifier("GenericSensor"))
        #expect(!BleBondVerificationPolicy.isAppleMobileModelIdentifier(nil))
    }

    @Test("Encrypted read verifies paired only with IOBluetooth corroboration or Current Time on confirmed Apple mobile hardware")
    func successRequiresIndependentCorroborationOrConfirmedAppleCurrentTime() {
        // 1. OS-paired iPhone (IOBluetooth paired match + Current Time 2A2B): verified.
        #expect(
            BleBondVerificationPolicy.evaluate(
                outcome: .succeeded,
                isCurrentTimeCharacteristic: true,
                isConfirmedAppleMobileDevice: true,
                hasIndependentOSPairedMatch: true,
                hasFallbackCharacteristic: true,
                wasPreviouslyBonded: false
            ) == .verifiedPaired
        )

        // 2. Same-Apple-Account iPhone (confirmed iPhone13,4 + Current Time 2A2B, no Classic IOBluetooth entry): verified.
        #expect(
            BleBondVerificationPolicy.evaluate(
                outcome: .succeeded,
                isCurrentTimeCharacteristic: true,
                isConfirmedAppleMobileDevice: true,
                hasIndependentOSPairedMatch: false,
                hasFallbackCharacteristic: false,
                wasPreviouslyBonded: false
            ) == .verifiedPaired
        )

        // 3. Plain public Battery read on an unverified / non-Apple peripheral: MUST NOT persist a false bond!
        let openBattery = BleBondVerificationPolicy.evaluate(
            outcome: .succeeded,
            isCurrentTimeCharacteristic: false,
            isConfirmedAppleMobileDevice: false,
            hasIndependentOSPairedMatch: false,
            hasFallbackCharacteristic: false,
            wasPreviouslyBonded: false
        )
        guard case let .transientUnverified(preserve, _) = openBattery else {
            Issue.record("Expected transientUnverified for open Battery read without OS corroboration, got \(openBattery)")
            return
        }
        #expect(!preserve)

        // 4. Plain Battery read even on an iPhone without IOBluetooth corroboration does not claim verified bond.
        let appleBatteryOnly = BleBondVerificationPolicy.evaluate(
            outcome: .succeeded,
            isCurrentTimeCharacteristic: false,
            isConfirmedAppleMobileDevice: true,
            hasIndependentOSPairedMatch: false,
            hasFallbackCharacteristic: false,
            wasPreviouslyBonded: false
        )
        guard case let .transientUnverified(preserveApple, _) = appleBatteryOnly else {
            Issue.record("Expected transientUnverified for Battery-only read without IOBluetooth match, got \(appleBatteryOnly)")
            return
        }
        #expect(!preserveApple)

        // 5. Battery read WITH independent IOBluetooth paired match verifies cleanly.
        #expect(
            BleBondVerificationPolicy.evaluate(
                outcome: .succeeded,
                isCurrentTimeCharacteristic: false,
                isConfirmedAppleMobileDevice: true,
                hasIndependentOSPairedMatch: true,
                hasFallbackCharacteristic: false,
                wasPreviouslyBonded: false
            ) == .verifiedPaired
        )
    }

    @Test("ATT auth rejection and peer-removed-pairing immediately conclude unbonded and clear persisted bond")
    func authErrorsClearBondImmediatelyWithoutFallbackSpam() {
        for outcome in [BleBondProbeOutcome.authRejected, .peerRemovedPairing] {
            #expect(
                BleBondVerificationPolicy.evaluate(
                    outcome: outcome,
                    isCurrentTimeCharacteristic: true,
                    isConfirmedAppleMobileDevice: true,
                    hasIndependentOSPairedMatch: true,
                    hasFallbackCharacteristic: true,
                    wasPreviouslyBonded: false
                ) == .unbondedClearPersisted
            )
            #expect(
                BleBondVerificationPolicy.evaluate(
                    outcome: outcome,
                    isCurrentTimeCharacteristic: true,
                    isConfirmedAppleMobileDevice: true,
                    hasIndependentOSPairedMatch: false,
                    hasFallbackCharacteristic: false,
                    wasPreviouslyBonded: true
                ) == .unbondedClearPersisted
            )
        }
    }

    @Test("Transient encryption timeout preserves previously bonded state and surfaces unverified for unbonded target")
    func encryptionTimeoutPreservesExistingBond() {
        let existingDecision = BleBondVerificationPolicy.evaluate(
            outcome: .encryptionTimedOut,
            isCurrentTimeCharacteristic: true,
            isConfirmedAppleMobileDevice: true,
            hasIndependentOSPairedMatch: true,
            hasFallbackCharacteristic: true,
            wasPreviouslyBonded: true
        )
        guard case let .transientUnverified(preserveExisting, _) = existingDecision else {
            Issue.record("Expected transientUnverified for encryptionTimedOut, got \(existingDecision)")
            return
        }
        #expect(preserveExisting)

        let freshDecision = BleBondVerificationPolicy.evaluate(
            outcome: .encryptionTimedOut,
            isCurrentTimeCharacteristic: true,
            isConfirmedAppleMobileDevice: true,
            hasIndependentOSPairedMatch: false,
            hasFallbackCharacteristic: false,
            wasPreviouslyBonded: false
        )
        guard case let .transientUnverified(preserveFresh, message) = freshDecision else {
            Issue.record("Expected transientUnverified for encryptionTimedOut, got \(freshDecision)")
            return
        }
        #expect(!preserveFresh)
        #expect(message.localizedCaseInsensitiveContains("refresh"))
    }

    @Test("Unsupported primary characteristic falls back to Battery only when OS-paired match exists")
    func unsupportedCharacteristicFallbackPolicy() {
        #expect(
            BleBondVerificationPolicy.evaluate(
                outcome: .unsupportedOrOtherError,
                isCurrentTimeCharacteristic: true,
                isConfirmedAppleMobileDevice: true,
                hasIndependentOSPairedMatch: true,
                hasFallbackCharacteristic: true,
                wasPreviouslyBonded: false
            ) == .tryFallbackCharacteristic
        )

        let noOSMatch = BleBondVerificationPolicy.evaluate(
            outcome: .unsupportedOrOtherError,
            isCurrentTimeCharacteristic: true,
            isConfirmedAppleMobileDevice: true,
            hasIndependentOSPairedMatch: false,
            hasFallbackCharacteristic: true,
            wasPreviouslyBonded: false
        )
        guard case let .transientUnverified(preserveNoMatch, _) = noOSMatch else {
            Issue.record("Expected transientUnverified without OS match fallback, got \(noOSMatch)")
            return
        }
        #expect(!preserveNoMatch)

        let exhaustedBonded = BleBondVerificationPolicy.evaluate(
            outcome: .unsupportedOrOtherError,
            isCurrentTimeCharacteristic: false,
            isConfirmedAppleMobileDevice: true,
            hasIndependentOSPairedMatch: true,
            hasFallbackCharacteristic: false,
            wasPreviouslyBonded: true
        )
        guard case let .transientUnverified(preserveBonded, _) = exhaustedBonded else {
            Issue.record("Expected transientUnverified preserving existing bond, got \(exhaustedBonded)")
            return
        }
        #expect(preserveBonded)
    }
}
