import Foundation
import Testing
@testable import ProxLockCore

@Suite("ProxLockConfig")
struct ProxLockConfigTests {
    @Test("Defaults match specification")
    func defaultsMatchSpec() {
        let config = ProxLockConfig()
        #expect(config.lockThreshold == -75)
        #expect(config.unlockThreshold == -65)
        #expect(config.lockDelaySeconds == 3.0)
        #expect(config.signalLossTimeoutSeconds == 60.0)
        #expect(config.schemaVersion == 2)
        #expect(config.activityGuardEnabled)
        #expect(config.activityGuardWindowSeconds == 5.0)
        #expect(config.manualLockGuardEnabled)
        #expect(config.walkAwayAction == .instantLockAndSleep)
        #expect(config.unlockCooldownSeconds == 10.0)
        #expect(config.unlockThreshold >= config.lockThreshold + 5)
    }

    @Test("Enforces hysteresis non-inversion invariant on init and mutation")
    func hysteresisNonInversionOnInitAndMutation() {
        let inverted = ProxLockConfig(lockThreshold: -60, unlockThreshold: -70)
        #expect(inverted.lockThreshold == -60)
        #expect(inverted.unlockThreshold == -55)

        var cfg = ProxLockConfig(lockThreshold: -75, unlockThreshold: -65)
        cfg.setLockThreshold(-62)
        #expect(cfg.lockThreshold == -62)
        #expect(cfg.unlockThreshold == -57)

        cfg.setUnlockThreshold(-70)
        #expect(cfg.unlockThreshold == -70)
        #expect(cfg.lockThreshold == -75)

        cfg.setLockThreshold(-10)
        #expect(cfg.lockThreshold == -50)
        #expect(cfg.unlockThreshold == -45)

        cfg.setUnlockThreshold(-120)
        #expect(cfg.unlockThreshold == -90)
        #expect(cfg.lockThreshold == -95)
    }

    @Test("Codable decoding enforces bounds clamping and hysteresis")
    func codableDecodingEnforcesClampingAndHysteresis() throws {
        let corruptedJSON = """
        {
          "lockThreshold": -50,
          "unlockThreshold": -80,
          "lockDelaySeconds": 0.1,
          "signalLossTimeoutSeconds": 999,
          "activityGuardEnabled": true,
          "activityGuardWindowSeconds": 5.0,
          "manualLockGuardEnabled": true,
          "walkAwayAction": "screensaver",
          "unlockCooldownSeconds": 1.0,
          "unlockAttemptTimeoutSeconds": 8.0,
          "emaAlpha": 5.0
        }
        """
        let data = try #require(corruptedJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(ProxLockConfig.self, from: data)

        #expect(decoded.lockThreshold == -50)
        #expect(decoded.unlockThreshold == -45)
        #expect(decoded.lockDelaySeconds == 1.0)
        #expect(decoded.signalLossTimeoutSeconds == 600.0)
        #expect(decoded.unlockCooldownSeconds == 3.0)
        #expect(decoded.emaAlpha == 1.0)
        #expect(decoded.walkAwayAction == .screensaver)
    }

    @Test("Migrates legacy v1 15s signal-loss default to 60s while preserving custom values")
    func migratesLegacyV1SignalLossDefault() throws {
        let legacyDefaultJSON = """
        {
          "lockThreshold": -75,
          "unlockThreshold": -65,
          "lockDelaySeconds": 3,
          "signalLossTimeoutSeconds": 15
        }
        """
        let migrated = try JSONDecoder().decode(ProxLockConfig.self, from: Data(legacyDefaultJSON.utf8))
        #expect(migrated.signalLossTimeoutSeconds == 60.0)
        #expect(migrated.schemaVersion == 2)

        let legacyCustomJSON = """
        {
          "signalLossTimeoutSeconds": 35
        }
        """
        let preservedCustom = try JSONDecoder().decode(ProxLockConfig.self, from: Data(legacyCustomJSON.utf8))
        #expect(preservedCustom.signalLossTimeoutSeconds == 35.0)

        let v2ExplicitFifteenJSON = """
        {
          "schemaVersion": 2,
          "signalLossTimeoutSeconds": 15
        }
        """
        let preservedV2 = try JSONDecoder().decode(ProxLockConfig.self, from: Data(v2ExplicitFifteenJSON.utf8))
        #expect(preservedV2.signalLossTimeoutSeconds == 15.0)
    }

    @Test("bondedDeviceID is cleared whenever it does not exactly match selectedDeviceID")
    func bondedDeviceIDStrictlyMatchesSelectedDeviceID() throws {
        let idA = UUID()
        let idB = UUID()

        let matching = ProxLockConfig(selectedDeviceID: idA, selectedDeviceName: "iPhone 12 Pro Max", bondedDeviceID: idA)
        #expect(matching.isSelectedDeviceBonded)
        #expect(matching.bondedDeviceID == idA)

        let mismatched = ProxLockConfig(selectedDeviceID: idA, selectedDeviceName: "iPhone 12 Pro Max", bondedDeviceID: idB)
        #expect(!mismatched.isSelectedDeviceBonded)
        #expect(mismatched.bondedDeviceID == nil)

        let unconfigured = ProxLockConfig(selectedDeviceID: nil, selectedDeviceName: nil, bondedDeviceID: idA)
        #expect(!unconfigured.isSelectedDeviceBonded)
        #expect(unconfigured.bondedDeviceID == nil)

        let tamperedJSON = """
        {
          "schemaVersion": 2,
          "selectedDeviceID": "\(idA.uuidString)",
          "bondedDeviceID": "\(idB.uuidString)"
        }
        """
        let decoded = try JSONDecoder().decode(ProxLockConfig.self, from: Data(tamperedJSON.utf8))
        #expect(!decoded.isSelectedDeviceBonded)
        #expect(decoded.bondedDeviceID == nil)

        var mutable = matching
        mutable.selectedDeviceID = idB
        #expect(!mutable.isSelectedDeviceBonded)
        #expect(mutable.bondedDeviceID == nil)
        mutable.setBondedDeviceID(idA)
        #expect(mutable.bondedDeviceID == nil)
        mutable.setBondedDeviceID(idB)
        #expect(mutable.isSelectedDeviceBonded)
    }

    @Test("Moving both limits together keeps their distance and stops at the first end of a range")
    func shiftThresholdsKeepsDistance() {
        for (lock, unlock) in [(-75, -65), (-95, -40), (-60, -55), (-95, -90), (-50, -40), (-80, -42)] {
            for delta in [-100, -7, -1, 0, 1, 7, 100] {
                var config = ProxLockConfig(lockThreshold: lock, unlockThreshold: unlock)
                config.shiftThresholds(by: delta)
                #expect(config.unlockThreshold - config.lockThreshold == unlock - lock)
                #expect(ProxLockConfig.lockThresholdRange.contains(config.lockThreshold))
                #expect(ProxLockConfig.unlockThresholdRange.contains(config.unlockThreshold))
                let moved = config.lockThreshold - lock
                let isAtEnd = delta < 0
                    ? config.lockThreshold == -95 || config.unlockThreshold == -90
                    : config.lockThreshold == -50 || config.unlockThreshold == -40
                #expect(moved == delta || (isAtEnd && moved * delta >= 0 && abs(moved) < abs(delta)))
            }
        }
        var config = ProxLockConfig(lockThreshold: -75, unlockThreshold: -65)
        config.shiftThresholds(by: 3)
        #expect(config.lockThreshold == -72)
        #expect(config.unlockThreshold == -62)
    }
}
