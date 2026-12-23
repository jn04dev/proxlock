import Foundation
import Testing
@testable import ProxLockCore

@Suite("ProxLockEngine")
struct ProxLockEngineTests {
    private let deviceID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let t0 = Date(timeIntervalSince1970: 10_000)

    private func makeConfiguredEngine(
        lockThreshold: Int = -75,
        unlockThreshold: Int = -65,
        lockDelay: TimeInterval = 3.0,
        signalLoss: TimeInterval = 15.0,
        activityGuard: Bool = true,
        manualGuard: Bool = true,
        walkAwayAction: WalkAwayAction = .instantLockAndSleep,
        departureConfirmation: TimeInterval = 3.0,
        maxFailedUnlocks: Int = 2,
        emaAlpha: Double = 1.0
    ) -> ProxLockEngine {
        let config = ProxLockConfig(
            lockThreshold: lockThreshold,
            unlockThreshold: unlockThreshold,
            lockDelaySeconds: lockDelay,
            signalLossTimeoutSeconds: signalLoss,
            activityGuardEnabled: activityGuard,
            activityGuardWindowSeconds: 5.0,
            manualLockGuardEnabled: manualGuard,
            walkAwayAction: walkAwayAction,
            unlockCooldownSeconds: 10.0,
            unlockAttemptTimeoutSeconds: 8.0,
            departureConfirmationSeconds: departureConfirmation,
            maxConsecutiveFailedUnlockAttempts: maxFailedUnlocks,
            emaAlpha: emaAlpha,
            selectedDeviceID: deviceID,
            selectedDeviceName: "Test iPhone"
        )
        var engine = ProxLockEngine(config: config, initialSessionState: .unlocked, initialBluetoothState: .poweredOn, now: t0)
        engine.handle(.rssiSample(rssi: -58, at: t0))
        engine.handle(.tick(at: t0, userIdleSeconds: 10, sessionState: .unlocked))
        return engine
    }

    private func firstAttemptUnlockID(in effects: [ProxLockEffect]) -> UUID? {
        for effect in effects {
            if case let .attemptUnlock(id) = effect {
                return id
            }
        }
        return nil
    }

    private func containsAttemptUnlock(_ effects: [ProxLockEffect]) -> Bool {
        firstAttemptUnlockID(in: effects) != nil
    }

    @Test("Stays unconfigured until a device is selected and resets cleanly when cleared")
    func unconfiguredUntilDeviceSelected() {
        var engine = ProxLockEngine(config: ProxLockConfig(), initialSessionState: .unlocked, initialBluetoothState: .poweredOn, now: t0)
        #expect(engine.state == .unconfigured)

        let effects = engine.handle(.configureDevice(id: deviceID, name: "Test iPhone", at: t0))
        #expect(engine.state == .scanning)
        #expect(effects.contains(.setScanMode(.reconnect)))

        engine.handle(.rssiSample(rssi: -60, at: t0.addingTimeInterval(1)))
        #expect(engine.state == .presentUnlocked)

        let clearEffects = engine.handle(.configureDevice(id: nil, name: nil, at: t0.addingTimeInterval(2)))
        #expect(engine.state == .unconfigured)
        #expect(clearEffects.contains(.setScanMode(.stopped)))
    }

    @Test("Walk-away locks after delay and preserves lock attribution during lock animation")
    func walkAwayLocksAfterDelayAndPreservesAttribution() {
        var engine = makeConfiguredEngine(lockDelay: 3.0, walkAwayAction: .screensaver)
        #expect(engine.state == .presentUnlocked)

        engine.handle(.rssiSample(rssi: -82, at: t0.addingTimeInterval(1)))
        let e1 = engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .awayGrace(since: t0.addingTimeInterval(1)))
        #expect(!e1.contains(.lockScreen(.screensaver)))

        let e2 = engine.handle(.tick(at: t0.addingTimeInterval(3.5), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .awayGrace(since: t0.addingTimeInterval(1)))
        #expect(!e2.contains(.lockScreen(.screensaver)))

        let e3 = engine.handle(.tick(at: t0.addingTimeInterval(4.0), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .lockedByProxLock)
        #expect(e3.contains(.lockScreen(.screensaver)))

        engine.handle(.tick(at: t0.addingTimeInterval(4.5), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .lockedByProxLock)

        engine.handle(.screenLocked(at: t0.addingTimeInterval(4.8)))
        #expect(engine.state == .lockedByProxLock)
        #expect(!engine.manualLockAwaitingDeparture)
    }

    @Test("A screen saver lock that macOS confirms after 6 seconds is still ProxLock's own, an instant lock is not",
          arguments: [(WalkAwayAction.screensaver, ProxLockState.lockedByProxLock), (.instantLockAndSleep, .lockedManually)])
    func slowScreenSaverLockAttribution(action: WalkAwayAction, expected: ProxLockState) {
        var engine = makeConfiguredEngine(lockDelay: 3.0, activityGuard: false, walkAwayAction: action)
        engine.handle(.rssiSample(rssi: -82, at: t0.addingTimeInterval(1)))
        for second in 1...10 {
            engine.handle(.tick(at: t0.addingTimeInterval(TimeInterval(second)), userIdleSeconds: 10, sessionState: .unlocked))
            if second == 4 { #expect(engine.state == .lockedByProxLock) }
        }
        engine.handle(.screenLocked(at: t0.addingTimeInterval(10.2)))
        #expect(engine.state == expected)
        #expect(engine.manualLockAwaitingDeparture == (expected == .lockedManually))
    }

    @Test("A screen saver that never locks the Mac stops counting as a lock after 10 seconds")
    func screenSaverAttributionExpires() {
        var engine = makeConfiguredEngine(lockDelay: 3.0, activityGuard: false, walkAwayAction: .screensaver)
        engine.handle(.rssiSample(rssi: -82, at: t0.addingTimeInterval(1)))
        for second in [1.0, 4, 14] {
            engine.handle(.tick(at: t0.addingTimeInterval(second), userIdleSeconds: 10, sessionState: .unlocked))
        }
        #expect(engine.state == .lockedByProxLock)
        engine.handle(.tick(at: t0.addingTimeInterval(14.5), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .scanning)
    }

    /// An engine whose away grace has run out while a limit is being dragged, with Activity Guard off.
    private func makeEngineAwayDuringThresholdDrag() -> ProxLockEngine {
        var engine = makeConfiguredEngine(lockDelay: 3.0, activityGuard: false)
        engine.handle(.thresholdDragChanged(isActive: true))
        engine.handle(.rssiSample(rssi: -80, at: t0.addingTimeInterval(1)))
        for second in 1...8 {
            let effects = engine.handle(.tick(at: t0.addingTimeInterval(TimeInterval(second)), userIdleSeconds: 0.1, sessionState: .unlocked))
            #expect(!effects.contains(.lockScreen(.instantLockAndSleep)))
        }
        #expect(engine.state == .awayGrace(since: t0.addingTimeInterval(1)))
        return engine
    }

    @Test("Never locks while a limit is being dragged, but does as soon as the drag ends with the iPhone still away")
    func thresholdDragHoldsBackLock() {
        var engine = makeEngineAwayDuringThresholdDrag()
        engine.handle(.thresholdDragChanged(isActive: false))
        let effects = engine.handle(.tick(at: t0.addingTimeInterval(9), userIdleSeconds: 0.1, sessionState: .unlocked))
        #expect(effects.contains(.lockScreen(.instantLockAndSleep)))
        #expect(engine.state == .lockedByProxLock)
    }

    @Test("A drag that ends on a limit the iPhone still meets cancels the lock")
    func thresholdDragToPresentCancelsLock() {
        var engine = makeEngineAwayDuringThresholdDrag()
        var config = engine.config
        config.setLockThreshold(-85)
        engine.handle(.updateConfig(config, at: t0.addingTimeInterval(8.5)))
        engine.handle(.thresholdDragChanged(isActive: false))
        for second in 9...14 { // before the 15 second signal loss limit
            let effects = engine.handle(.tick(at: t0.addingTimeInterval(TimeInterval(second)), userIdleSeconds: 0.1, sessionState: .unlocked))
            #expect(!effects.contains(.lockScreen(.instantLockAndSleep)))
        }
        #expect(engine.state == .presentUnlocked)
    }

    @Test("A drag whose end is never reported can't outlast a lock, sleep or user switch")
    func thresholdDragNeverSticks() {
        let endings: [ProxLockEvent] = [
            .screenLocked(at: t0.addingTimeInterval(1)),
            .systemWillSleep(at: t0.addingTimeInterval(1)),
            .tick(at: t0.addingTimeInterval(1), userIdleSeconds: 0.1, sessionState: .offConsole)
        ]
        for ending in endings {
            var engine = makeConfiguredEngine()
            engine.handle(.thresholdDragChanged(isActive: true))
            #expect(engine.isThresholdDragActive)
            engine.handle(ending)
            #expect(!engine.isThresholdDragActive, "\(ending)")
        }
    }

    @Test("Brief RSSI dip recovers during away grace without locking")
    func briefDipRecoversDuringAwayGrace() {
        var engine = makeConfiguredEngine(lockDelay: 3.0)

        engine.handle(.rssiSample(rssi: -82, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .awayGrace(since: t0.addingTimeInterval(1)))

        engine.handle(.rssiSample(rssi: -70, at: t0.addingTimeInterval(2)))
        #expect(engine.state == .presentUnlocked)

        let effects = engine.handle(.tick(at: t0.addingTimeInterval(5), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .presentUnlocked)
        #expect(effects.filter { if case .lockScreen = $0 { return true }; return false }.isEmpty)
    }

    @Test("Signal loss timeout triggers away grace and lock")
    func signalLossTimeoutTriggersAwayGraceAndLock() {
        var engine = makeConfiguredEngine(lockDelay: 3.0, signalLoss: 15.0)

        engine.handle(.tick(at: t0.addingTimeInterval(14), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .presentUnlocked)

        engine.handle(.tick(at: t0.addingTimeInterval(15), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .awayGrace(since: t0.addingTimeInterval(15)))

        let lockEffects = engine.handle(.tick(at: t0.addingTimeInterval(18), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .lockedByProxLock)
        #expect(lockEffects.contains(.lockScreen(.instantLockAndSleep)))
    }

    @Test("Activity Guard suppresses lock and handles low-power backoff exit without false lock")
    func activityGuardSuppressesLockAndHandlesBackoff() {
        var engine = makeConfiguredEngine(lockDelay: 2.0, signalLoss: 15.0, activityGuard: true)

        let eBackoff = engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 0.5, sessionState: .unlocked))
        #expect(engine.scanMode == .lowPowerBackoff)
        #expect(engine.isActivitySuppressed)
        #expect(eBackoff.contains(.setScanMode(.lowPowerBackoff)))

        engine.handle(.rssiSample(rssi: -88, at: t0.addingTimeInterval(2)))
        engine.handle(.tick(at: t0.addingTimeInterval(2), userIdleSeconds: 1.0, sessionState: .unlocked))
        #expect(engine.state == .presentUnlocked)

        engine.handle(.tick(at: t0.addingTimeInterval(60), userIdleSeconds: 0.5, sessionState: .unlocked))
        #expect(engine.state == .presentUnlocked)

        let eWakeScan = engine.handle(.tick(at: t0.addingTimeInterval(63.5), userIdleSeconds: 3.5, sessionState: .unlocked))
        #expect(engine.scanMode == .active)
        #expect(eWakeScan.contains(.setScanMode(.active)))
        #expect(engine.state == .presentUnlocked)

        engine.handle(.tick(at: t0.addingTimeInterval(65.5), userIdleSeconds: 5.5, sessionState: .unlocked))
        #expect(engine.state == .presentUnlocked)
    }

    @Test("Resuming from low-power backoff grants a clean probe grace window even with short signal-loss timeout")
    func backoffResumeGrantsProbeGraceWindow() {
        var engine = makeConfiguredEngine(lockDelay: 2.0, signalLoss: 5.0, activityGuard: true)

        // Enter low-power backoff while actively typing.
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 0.5, sessionState: .unlocked))
        #expect(engine.scanMode == .lowPowerBackoff)

        // User stops typing and jumps past activityGuardWindowSeconds (5s): exits backoff cleanly.
        let resumeTime = t0.addingTimeInterval(30)
        let eResume = engine.handle(.tick(at: resumeTime, userIdleSeconds: 6.0, sessionState: .unlocked))
        #expect(engine.scanMode == .active)
        #expect(eResume.contains(.setScanMode(.active)))
        #expect(engine.state == .presentUnlocked)

        // At +7s (> 5s signalLoss, < 10s backoffResumeGraceSeconds), MUST NOT false-lock yet.
        engine.handle(.tick(at: resumeTime.addingTimeInterval(7), userIdleSeconds: 13.0, sessionState: .unlocked))
        #expect(engine.state == .presentUnlocked)

        // Once full 10s backoff-resume grace expires with still zero samples, awayGrace begins.
        engine.handle(.tick(at: resumeTime.addingTimeInterval(10.5), userIdleSeconds: 16.5, sessionState: .unlocked))
        #expect(engine.state == .awayGrace(since: resumeTime.addingTimeInterval(10.5)))
    }

    @Test("Fresh active-mode RSSI during low-power backoff is preserved on resume without Waiting flicker")
    func activeModeRssiDuringBackoffIsPreservedOnResume() {
        var engine = makeConfiguredEngine(lockDelay: 2.0, signalLoss: 15.0, activityGuard: true)

        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 0.5, sessionState: .unlocked))
        #expect(engine.scanMode == .lowPowerBackoff)

        // Active HCI readRSSI keeps delivering fresh samples while user types.
        let freshSampleAt = t0.addingTimeInterval(29)
        engine.handle(.rssiSample(rssi: -49, at: freshSampleAt))

        let resumeTime = t0.addingTimeInterval(30)
        let eResume = engine.handle(.tick(at: resumeTime, userIdleSeconds: 6.0, sessionState: .unlocked))
        #expect(engine.scanMode == .active)
        #expect(eResume.contains(.setScanMode(.active)))
        #expect(engine.state == .presentUnlocked)
        #expect(engine.rssiFilter.rawRssi == -49)
        #expect(engine.rssiFilter.smoothedRssi != nil)
    }

    @Test("Low-power backoff resume edge cases: weak fresh sample locks immediately; stale 5s and future samples reset with grace")
    func backoffResumeEdgeCases() {
        // 1. Weak fresh sample (< 5s old) during backoff -> immediate awayGrace on resume (no 10s grace).
        var weakEngine = makeConfiguredEngine(lockDelay: 2.0, signalLoss: 15.0, activityGuard: true)
        weakEngine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 0.5, sessionState: .unlocked))
        #expect(weakEngine.scanMode == .lowPowerBackoff)
        weakEngine.handle(.rssiSample(rssi: -86, at: t0.addingTimeInterval(29)))
        let resumeWeak = t0.addingTimeInterval(30)
        weakEngine.handle(.tick(at: resumeWeak, userIdleSeconds: 6.0, sessionState: .unlocked))
        #expect(weakEngine.scanMode == .active)
        weakEngine.handle(.tick(at: resumeWeak.addingTimeInterval(1), userIdleSeconds: 7.0, sessionState: .unlocked))
        #expect(weakEngine.state == .awayGrace(since: resumeWeak.addingTimeInterval(1)))

        // 2. Sample exactly 5.0s old (== backoffFreshSampleWindowSeconds) -> resets filter and grants 10s grace.
        var boundaryEngine = makeConfiguredEngine(lockDelay: 2.0, signalLoss: 5.0, activityGuard: true)
        boundaryEngine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 0.5, sessionState: .unlocked))
        boundaryEngine.handle(.rssiSample(rssi: -86, at: t0.addingTimeInterval(25)))
        let resumeBoundary = t0.addingTimeInterval(30)
        boundaryEngine.handle(.tick(at: resumeBoundary, userIdleSeconds: 6.0, sessionState: .unlocked))
        #expect(boundaryEngine.rssiFilter.rawRssi == nil)
        boundaryEngine.handle(.tick(at: resumeBoundary.addingTimeInterval(7), userIdleSeconds: 13.0, sessionState: .unlocked))
        #expect(boundaryEngine.state == .presentUnlocked)

        // 3. Future-dated sample (negative age after clock jump) -> resets filter safely and grants grace.
        var clockJumpEngine = makeConfiguredEngine(lockDelay: 2.0, signalLoss: 5.0, activityGuard: true)
        clockJumpEngine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 0.5, sessionState: .unlocked))
        clockJumpEngine.handle(.rssiSample(rssi: -86, at: t0.addingTimeInterval(40)))
        let resumeJump = t0.addingTimeInterval(30)
        clockJumpEngine.handle(.tick(at: resumeJump, userIdleSeconds: 6.0, sessionState: .unlocked))
        #expect(clockJumpEngine.rssiFilter.rawRssi == nil)
        clockJumpEngine.handle(.tick(at: resumeJump.addingTimeInterval(7), userIdleSeconds: 13.0, sessionState: .unlocked))
        #expect(clockJumpEngine.state == .presentUnlocked)
    }

    @Test("Bond verification and friendly name upgrades strictly bind to selectedDeviceID")
    func bondVerificationAndNameUpgradeSecurityInvariants() {
        var engine = makeConfiguredEngine()
        let strangerID = UUID()

        // Stranger UUID cannot mark our target bonded or overwrite its name.
        engine.handle(.markDeviceBonded(id: strangerID))
        #expect(!engine.config.isSelectedDeviceBonded)
        engine.handle(.updateSelectedDeviceName(id: strangerID, name: "Spoofed iPhone"))
        #expect(engine.config.selectedDeviceName == "Test iPhone")

        // Matching selectedDeviceID marks bonded and upgrades name without resetting RSSI.
        engine.handle(.markDeviceBonded(id: deviceID))
        #expect(engine.config.isSelectedDeviceBonded)
        engine.handle(.updateSelectedDeviceName(id: deviceID, name: "iPhone 12 Pro Max"))
        #expect(engine.config.selectedDeviceName == "iPhone 12 Pro Max")
        #expect(engine.state == .presentUnlocked)
        #expect(engine.rssiFilter.rawRssi == -58)

        // Clearing bond only affects matching selectedDeviceID.
        engine.handle(.clearDeviceBond(id: strangerID))
        #expect(engine.config.isSelectedDeviceBonded)
        engine.handle(.clearDeviceBond(id: deviceID))
        #expect(!engine.config.isSelectedDeviceBonded)
        engine.handle(.markDeviceBonded(id: deviceID))
        #expect(engine.config.isSelectedDeviceBonded)

        // Switching to a new UUID MUST immediately clear previous bondedDeviceID.
        engine.handle(.configureDevice(id: strangerID, name: "Other iPhone", at: t0.addingTimeInterval(5)))
        #expect(!engine.config.isSelectedDeviceBonded)
        #expect(engine.config.bondedDeviceID == nil)
    }

    @Test("Default 60s signal-loss timeout avoids false lock during 45s advertising lull")
    func defaultSixtySecondSignalLossTimeout() {
        let defaultConfig = ProxLockConfig(selectedDeviceID: deviceID, selectedDeviceName: "Test iPhone")
        var engine = ProxLockEngine(config: defaultConfig, initialSessionState: .unlocked, initialBluetoothState: .poweredOn, now: t0)
        engine.handle(.rssiSample(rssi: -58, at: t0))
        engine.handle(.tick(at: t0, userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .presentUnlocked)

        engine.handle(.tick(at: t0.addingTimeInterval(45), userIdleSeconds: 55, sessionState: .unlocked))
        #expect(engine.state == .presentUnlocked)

        engine.handle(.tick(at: t0.addingTimeInterval(60), userIdleSeconds: 70, sessionState: .unlocked))
        #expect(engine.state == .awayGrace(since: t0.addingTimeInterval(60)))
    }

    @Test("Activity Guard cancels active away grace when user starts typing")
    func activityGuardCancelsAwayGrace() {
        var engine = makeConfiguredEngine(lockDelay: 3.0, activityGuard: true)

        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .awayGrace(since: t0.addingTimeInterval(1)))

        engine.handle(.tick(at: t0.addingTimeInterval(2), userIdleSeconds: 0.2, sessionState: .unlocked))
        #expect(engine.state == .presentUnlocked)
    }

    @Test("Activity Guard disabled allows lock while typing")
    func activityGuardDisabledAllowsLockWhileTyping() {
        var engine = makeConfiguredEngine(lockDelay: 2.0, activityGuard: false)

        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 0.1, sessionState: .unlocked))
        #expect(engine.state == .awayGrace(since: t0.addingTimeInterval(1)))

        let effects = engine.handle(.tick(at: t0.addingTimeInterval(3), userIdleSeconds: 0.1, sessionState: .unlocked))
        #expect(engine.state == .lockedByProxLock)
        #expect(effects.contains(.lockScreen(.instantLockAndSleep)))
    }

    @Test("One weak RSSI sample plus silence before signal loss does NOT disarm Manual-Lock Guard")
    func singleWeakSamplePlusTickDoesNotDisarmManualLockGuard() {
        var engine = makeConfiguredEngine(
            lockThreshold: -75,
            unlockThreshold: -65,
            signalLoss: 15.0,
            manualGuard: true,
            departureConfirmation: 3.0
        )

        engine.handle(.screenLocked(at: t0.addingTimeInterval(1)))
        #expect(engine.state == .lockedManually)
        #expect(engine.manualLockAwaitingDeparture)

        // Single weak sample at +2s.
        engine.handle(.rssiSample(rssi: -82, at: t0.addingTimeInterval(2)))

        // Timer tick at +6s (past 3s departureConfirmation, before 15s signalLoss) with NO fresh weak sample.
        engine.handle(.tick(at: t0.addingTimeInterval(6), userIdleSeconds: 6, sessionState: .locked))
        #expect(engine.manualLockAwaitingDeparture)

        // Strong sample at +7s MUST NOT unlock because departure was never confirmed by a fresh weak sample!
        let strongAtDesk = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(7)))
        #expect(engine.manualLockAwaitingDeparture)
        #expect(!containsAttemptUnlock(strongAtDesk))

        // Sustained weak samples (>= 3s apart) DO confirm departure.
        engine.handle(.rssiSample(rssi: -84, at: t0.addingTimeInterval(10)))
        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(13.5)))
        #expect(!engine.manualLockAwaitingDeparture)

        let unlockEffects = engine.handle(.rssiSample(rssi: -58, at: t0.addingTimeInterval(15)))
        #expect(containsAttemptUnlock(unlockEffects))
    }

    @Test("Manual-Lock Guard ignores Bluetooth power-off as departure and disarms on real signal loss")
    func manualLockGuardIgnoresBluetoothOffAndDisarmsOnSignalLoss() {
        var engine = makeConfiguredEngine(signalLoss: 15.0, manualGuard: true)

        engine.handle(.screenLocked(at: t0.addingTimeInterval(1)))
        #expect(engine.manualLockAwaitingDeparture)

        engine.handle(.bluetoothStateChanged(.poweredOff, at: t0.addingTimeInterval(2)))
        engine.handle(.tick(at: t0.addingTimeInterval(30), userIdleSeconds: 30, sessionState: .locked))
        engine.handle(.bluetoothStateChanged(.poweredOn, at: t0.addingTimeInterval(31)))
        #expect(engine.manualLockAwaitingDeparture)

        // Clearly past 15s timeout (+47 vs reference +31).
        engine.handle(.tick(at: t0.addingTimeInterval(47), userIdleSeconds: 47, sessionState: .locked))
        #expect(!engine.manualLockAwaitingDeparture)
        #expect(engine.rssiFilter.smoothedRssi == nil)

        let unlockEffects = engine.handle(.rssiSample(rssi: -58, at: t0.addingTimeInterval(50)))
        #expect(containsAttemptUnlock(unlockEffects))
    }

    @Test("Manual-Lock Guard disabled allows immediate proximity unlock")
    func manualLockGuardDisabledAllowsImmediateUnlock() {
        var engine = makeConfiguredEngine(manualGuard: false)

        engine.handle(.screenLocked(at: t0.addingTimeInterval(1)))
        #expect(engine.state == .lockedManually)
        #expect(!engine.manualLockAwaitingDeparture)

        let unlockEffects = engine.handle(.rssiSample(rssi: -58, at: t0.addingTimeInterval(2)))
        #expect(engine.state == .unlocking(attemptAt: t0.addingTimeInterval(2)))
        #expect(containsAttemptUnlock(unlockEffects))
    }

    @Test("Single-flight unlock refuses overlapping attempts and times out to cooldown")
    func singleFlightUnlockAndTimeoutToCooldown() throws {
        var engine = makeConfiguredEngine(lockDelay: 1.0)

        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.tick(at: t0.addingTimeInterval(2), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.screenLocked(at: t0.addingTimeInterval(2.2)))

        let e1 = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(5)))
        _ = try #require(firstAttemptUnlockID(in: e1))
        #expect(engine.state == .unlocking(attemptAt: t0.addingTimeInterval(5)))

        // Second strong sample during unlocking must emit nothing (single-flight).
        let eOverlap = engine.handle(.rssiSample(rssi: -50, at: t0.addingTimeInterval(5.5)))
        #expect(eOverlap.isEmpty)

        // 8s attempt timeout aborts unlock and enters 10s cooldown.
        let eTimeout = engine.handle(.tick(at: t0.addingTimeInterval(13.5), userIdleSeconds: 13.5, sessionState: .locked))
        #expect(eTimeout.contains(.abortUnlock))
        #expect(engine.state == .unlockCooldown(until: t0.addingTimeInterval(23.5)))
        #expect(engine.consecutiveUnconfirmedUnlockAttempts == 1)
    }

    @Test("Signal loss during unlock cooldown resets stale RSSI and does NOT phantom-retry when cooldown expires")
    func signalLossDuringCooldownResetsStaleRssiAndDoesNotPhantomRetry() throws {
        var engine = makeConfiguredEngine(lockDelay: 1.0, signalLoss: 8.0)

        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.tick(at: t0.addingTimeInterval(2), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.screenLocked(at: t0.addingTimeInterval(2.2)))

        let e1 = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(5)))
        let attemptID = try #require(firstAttemptUnlockID(in: e1))
        engine.handle(.unlockCompleted(attemptID: attemptID, success: true, at: t0.addingTimeInterval(6)))
        #expect(engine.state == .unlockCooldown(until: t0.addingTimeInterval(16)))

        let eCooldownEnd = engine.handle(.tick(at: t0.addingTimeInterval(16), userIdleSeconds: 16, sessionState: .locked))
        #expect(engine.state == .lockedByProxLock)
        #expect(engine.rssiFilter.smoothedRssi == nil)
        #expect(!containsAttemptUnlock(eCooldownEnd))
    }

    @Test("Off-console fast user switching preserves failed-unlock lockout counter")
    func offConsoleFastUserSwitchingPreservesFailedUnlockCounter() throws {
        var engine = makeConfiguredEngine(lockDelay: 1.0, maxFailedUnlocks: 2)

        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.tick(at: t0.addingTimeInterval(2), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.screenLocked(at: t0.addingTimeInterval(2.2)))

        // Failed attempt 1 -> enters cooldown with counter = 1
        let e1 = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(5)))
        let id1 = try #require(firstAttemptUnlockID(in: e1))
        engine.handle(.unlockCompleted(attemptID: id1, success: true, at: t0.addingTimeInterval(6)))
        #expect(engine.consecutiveUnconfirmedUnlockAttempts == 1)

        // User switches to another macOS account (off-console): MUST NOT clear failure counter!
        let offConsoleEffects = engine.handle(.tick(at: t0.addingTimeInterval(8), userIdleSeconds: 8, sessionState: .offConsole))
        #expect(engine.consecutiveUnconfirmedUnlockAttempts == 1)
        #expect(offConsoleEffects.contains(.setScanMode(.stopped)))
        #expect(engine.state != .presentUnlocked)
    }

    @Test("Returning locked after extended off-console interval does NOT disarm Manual-Lock Guard")
    func returningLockedAfterOffConsolePreservesManualLockGuard() {
        var engine = makeConfiguredEngine(signalLoss: 15.0, manualGuard: true)

        engine.handle(.screenLocked(at: t0.addingTimeInterval(1)))
        #expect(engine.state == .lockedManually)
        #expect(engine.manualLockAwaitingDeparture)

        // Switch to another user (off-console) for 60 seconds (> 15s signalLoss timeout).
        engine.handle(.tick(at: t0.addingTimeInterval(2), userIdleSeconds: 2, sessionState: .offConsole))
        #expect(engine.scanMode == .stopped)

        // Return to the locked console at +65s -> unmonitored time MUST NOT count as departure!
        engine.handle(.tick(at: t0.addingTimeInterval(65), userIdleSeconds: 65, sessionState: .locked))
        #expect(engine.manualLockAwaitingDeparture)

        let strongAtDesk = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(66)))
        #expect(engine.manualLockAwaitingDeparture)
        #expect(!containsAttemptUnlock(strongAtDesk))
    }

    @Test("Caps consecutive failed unlock attempts with default 3s departure confirmation until manual unlock or password update")
    func capsConsecutiveFailedUnlockAttemptsWithDefaultDepartureConfirmation() throws {
        var engine = makeConfiguredEngine(lockDelay: 1.0, departureConfirmation: 3.0, maxFailedUnlocks: 2)

        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.tick(at: t0.addingTimeInterval(2), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.screenLocked(at: t0.addingTimeInterval(2.2)))

        // Attempt 1 fails
        let e1 = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(5)))
        let id1 = try #require(firstAttemptUnlockID(in: e1))
        engine.handle(.unlockCompleted(attemptID: id1, success: true, at: t0.addingTimeInterval(6)))
        #expect(engine.consecutiveUnconfirmedUnlockAttempts == 1)

        // Cooldown ends + genuine sustained departure (2 weak samples >= 3s apart) + return -> Attempt 2
        engine.handle(.tick(at: t0.addingTimeInterval(16.5), userIdleSeconds: 16.5, sessionState: .locked))
        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(18)))
        engine.handle(.rssiSample(rssi: -86, at: t0.addingTimeInterval(21.5)))
        let e2 = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(23)))
        let id2 = try #require(firstAttemptUnlockID(in: e2))
        engine.handle(.unlockCompleted(attemptID: id2, success: true, at: t0.addingTimeInterval(24)))
        #expect(engine.consecutiveUnconfirmedUnlockAttempts == 2)
        #expect(engine.isAutoUnlockLockedOut)

        // Cooldown ends + another sustained depart + return -> Attempt 3 MUST BE BLOCKED!
        engine.handle(.tick(at: t0.addingTimeInterval(35), userIdleSeconds: 35, sessionState: .locked))
        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(36)))
        engine.handle(.rssiSample(rssi: -86, at: t0.addingTimeInterval(40)))
        let e3 = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(42)))
        #expect(!containsAttemptUnlock(e3))
        #expect(engine.state == .lockedByProxLock)

        // Updating password clears lockout and immediately allows unlock since phone is present.
        let eUpdated = engine.handle(.passwordUpdated(at: t0.addingTimeInterval(45)))
        #expect(!engine.isAutoUnlockLockedOut)
        #expect(engine.consecutiveUnconfirmedUnlockAttempts == 0)
        #expect(containsAttemptUnlock(eUpdated))
    }

    @Test("Stale unlockCompleted from previous attempt ID is ignored")
    func staleUnlockCompletionIsIgnored() throws {
        var engine = makeConfiguredEngine(lockDelay: 1.0, departureConfirmation: 0.0, maxFailedUnlocks: 3)

        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.tick(at: t0.addingTimeInterval(2), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.screenLocked(at: t0.addingTimeInterval(2.2)))

        let e1 = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(5)))
        let staleID = try #require(firstAttemptUnlockID(in: e1))
        engine.handle(.tick(at: t0.addingTimeInterval(13.5), userIdleSeconds: 13.5, sessionState: .locked))

        engine.handle(.tick(at: t0.addingTimeInterval(24), userIdleSeconds: 24, sessionState: .locked))
        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(25)))
        let e2 = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(26)))
        let currentID = try #require(firstAttemptUnlockID(in: e2))
        #expect(currentID != staleID)
        #expect(engine.state == .unlocking(attemptAt: t0.addingTimeInterval(26)))

        engine.handle(.unlockCompleted(attemptID: staleID, success: false, at: t0.addingTimeInterval(26.5)))
        #expect(engine.state == .unlocking(attemptAt: t0.addingTimeInterval(26)))
    }

    @Test("Screen unlocked mid-sequence aborts unlock immediately and resets failure counter")
    func screenUnlockedMidSequenceAbortsUnlock() throws {
        var engine = makeConfiguredEngine(lockDelay: 1.0)
        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.tick(at: t0.addingTimeInterval(2), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.screenLocked(at: t0.addingTimeInterval(2.2)))

        let e1 = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(5)))
        _ = try #require(firstAttemptUnlockID(in: e1))
        #expect(engine.state == .unlocking(attemptAt: t0.addingTimeInterval(5)))

        let abortEffects = engine.handle(.screenUnlocked(at: t0.addingTimeInterval(5.2)))
        #expect(abortEffects.contains(.abortUnlock))
        #expect(engine.state == .presentUnlocked)
        #expect(engine.consecutiveUnconfirmedUnlockAttempts == 0)
    }

    @Test("Lock failure backs off instead of hammering lockScreen in a tight loop")
    func lockFailureBacksOff() {
        var engine = makeConfiguredEngine(lockDelay: 1.0)

        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        let lockEffects = engine.handle(.tick(at: t0.addingTimeInterval(2), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(lockEffects.contains(.lockScreen(.instantLockAndSleep)))

        engine.handle(.lockFailed(at: t0.addingTimeInterval(2.5)))
        #expect(engine.state == .scanning)

        let duringBackoff = engine.handle(.tick(at: t0.addingTimeInterval(10), userIdleSeconds: 20, sessionState: .unlocked))
        #expect(engine.state == .scanning)
        #expect(duringBackoff.filter { if case .lockScreen = $0 { return true }; return false }.isEmpty)
    }

    @Test("Sleep, wake, and Bluetooth reset recover cleanly without false lock")
    func sleepWakeAndBluetoothResetRecovery() {
        var engine = makeConfiguredEngine(lockDelay: 3.0, signalLoss: 15.0)

        engine.handle(.rssiSample(rssi: -82, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .awayGrace(since: t0.addingTimeInterval(1)))

        let sleepEffects = engine.handle(.systemWillSleep(at: t0.addingTimeInterval(2)))
        #expect(sleepEffects.contains(.setScanMode(.stopped)))
        #expect(engine.state == .scanning)
        #expect(engine.rssiFilter.smoothedRssi == nil)

        let wakeEffects = engine.handle(.systemDidWake(at: t0.addingTimeInterval(100), sessionState: .unlocked))
        #expect(wakeEffects.contains(.setScanMode(.reconnect)))
        #expect(engine.state == .scanning)

        engine.handle(.tick(at: t0.addingTimeInterval(102), userIdleSeconds: 10, sessionState: .unlocked))
        #expect(engine.state == .scanning)

        let resetEffects = engine.handle(.bluetoothStateChanged(.resetting, at: t0.addingTimeInterval(103)))
        #expect(resetEffects.contains(.setScanMode(.stopped)))

        let onEffects = engine.handle(.bluetoothStateChanged(.poweredOn, at: t0.addingTimeInterval(105)))
        #expect(onEffects.contains(.setScanMode(.reconnect)))
    }

    @Test("Pause suppresses proximity and timed pause auto-resumes")
    func pauseAndTimedAutoResume() {
        var engine = makeConfiguredEngine()

        let expiry = t0.addingTimeInterval(3600)
        let pauseEffects = engine.handle(.pause(until: expiry, at: t0.addingTimeInterval(1)))
        #expect(engine.state == .paused(until: expiry))
        #expect(pauseEffects.contains(.setScanMode(.stopped)))

        engine.handle(.rssiSample(rssi: -95, at: t0.addingTimeInterval(10)))
        engine.handle(.tick(at: t0.addingTimeInterval(3599), userIdleSeconds: 3599, sessionState: .unlocked))
        #expect(engine.state == .paused(until: expiry))

        let resumeEffects = engine.handle(.tick(at: expiry, userIdleSeconds: 3600, sessionState: .unlocked))
        #expect(engine.state == .scanning)
        #expect(resumeEffects.contains(.setScanMode(.reconnect)))
    }

    @Test("Off-console time does not disarm Manual-Lock Guard when screenIsLocked arrives before the next tick")
    func offConsoleThenLockNotificationKeepsManualLockGuard() {
        var engine = makeConfiguredEngine()
        engine.handle(.screenLocked(at: t0.addingTimeInterval(1)))
        #expect(engine.manualLockAwaitingDeparture)

        for second in 2...64 {
            engine.handle(.tick(at: t0.addingTimeInterval(Double(second)), userIdleSeconds: 2, sessionState: .offConsole))
        }
        engine.handle(.screenLocked(at: t0.addingTimeInterval(65)))
        engine.handle(.tick(at: t0.addingTimeInterval(65.5), userIdleSeconds: 2, sessionState: .locked))
        #expect(engine.manualLockAwaitingDeparture)

        let effects = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(66)))
        #expect(!containsAttemptUnlock(effects))
    }

    /// Walks away at +1s, is locked by ProxLock at +4s and starts unlocking on return at +10s.
    private func makeUnlockingEngine() throws -> (engine: ProxLockEngine, attemptID: UUID) {
        var engine = makeConfiguredEngine()
        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(1)))
        engine.handle(.tick(at: t0.addingTimeInterval(1), userIdleSeconds: 10, sessionState: .unlocked))
        engine.handle(.tick(at: t0.addingTimeInterval(4), userIdleSeconds: 13, sessionState: .unlocked))
        engine.handle(.screenLocked(at: t0.addingTimeInterval(4.2)))
        let effects = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(10)))
        return (engine, try #require(firstAttemptUnlockID(in: effects)))
    }

    @Test("Bluetooth reset during an unlock cools down, then unlocks without counting a failed attempt")
    func bluetoothResetDuringUnlockRecovers() throws {
        var (engine, _) = try makeUnlockingEngine()

        let resetEffects = engine.handle(.bluetoothStateChanged(.resetting, at: t0.addingTimeInterval(10.5)))
        #expect(resetEffects.contains(.abortUnlock))
        #expect(engine.state == .unlockCooldown(until: t0.addingTimeInterval(20.5)))

        engine.handle(.bluetoothStateChanged(.poweredOn, at: t0.addingTimeInterval(12)))
        let early = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(13)))
        #expect(!containsAttemptUnlock(early))
        #expect(engine.consecutiveUnconfirmedUnlockAttempts == 0)

        let afterCooldown = engine.handle(.tick(at: t0.addingTimeInterval(21), userIdleSeconds: 30, sessionState: .locked))
        #expect(containsAttemptUnlock(afterCooldown))
    }

    @Test("Sleep during an unlock does not turn ProxLock's own lock into a manual one")
    func sleepDuringUnlockKeepsLockOrigin() throws {
        var (engine, _) = try makeUnlockingEngine()

        engine.handle(.systemWillSleep(at: t0.addingTimeInterval(10.5)))
        engine.handle(.systemDidWake(at: t0.addingTimeInterval(60), sessionState: .locked))
        #expect(!engine.manualLockAwaitingDeparture)

        engine.handle(.tick(at: t0.addingTimeInterval(61), userIdleSeconds: 60, sessionState: .locked))
        #expect(engine.state == .lockedByProxLock)
        let effects = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(62)))
        #expect(containsAttemptUnlock(effects))
    }

    @Test("A typed password that did not unlock is still reported after unlocking by hand")
    func typedPasswordFailureSurvivesManualUnlock() throws {
        var (engine, attemptID) = try makeUnlockingEngine()
        engine.handle(.unlockCompleted(attemptID: attemptID, success: true, at: t0.addingTimeInterval(11)))
        #expect(!engine.snapshot.typedPasswordDidNotUnlock)

        engine.handle(.screenUnlocked(at: t0.addingTimeInterval(16)))
        engine.handle(.tick(at: t0.addingTimeInterval(17), userIdleSeconds: 1, sessionState: .unlocked))
        #expect(engine.snapshot.typedPasswordDidNotUnlock)

        engine.handle(.passwordUpdated(at: t0.addingTimeInterval(30)))
        #expect(!engine.snapshot.typedPasswordDidNotUnlock)
    }

    @Test("A working unlock, or an attempt that never typed, does not blame the saved password")
    func workingUnlockDoesNotBlamePassword() throws {
        var (working, workingID) = try makeUnlockingEngine()
        working.handle(.unlockCompleted(attemptID: workingID, success: true, at: t0.addingTimeInterval(11)))
        working.handle(.screenUnlocked(at: t0.addingTimeInterval(12.5)))
        #expect(!working.snapshot.typedPasswordDidNotUnlock)

        var (notTyped, notTypedID) = try makeUnlockingEngine()
        notTyped.handle(.unlockCompleted(attemptID: notTypedID, success: false, at: t0.addingTimeInterval(11)))
        notTyped.handle(.screenUnlocked(at: t0.addingTimeInterval(40)))
        #expect(!notTyped.snapshot.typedPasswordDidNotUnlock)
    }

    @Test("A later working unlock clears an earlier typed-password failure")
    func laterWorkingUnlockClearsPasswordFailure() throws {
        var (engine, attemptID) = try makeUnlockingEngine()
        engine.handle(.unlockCompleted(attemptID: attemptID, success: true, at: t0.addingTimeInterval(11)))
        engine.handle(.screenUnlocked(at: t0.addingTimeInterval(20)))
        #expect(engine.snapshot.typedPasswordDidNotUnlock)

        engine.handle(.rssiSample(rssi: -85, at: t0.addingTimeInterval(100)))
        engine.handle(.tick(at: t0.addingTimeInterval(100), userIdleSeconds: 60, sessionState: .unlocked))
        engine.handle(.tick(at: t0.addingTimeInterval(103), userIdleSeconds: 63, sessionState: .unlocked))
        engine.handle(.screenLocked(at: t0.addingTimeInterval(103.2)))
        let effects = engine.handle(.rssiSample(rssi: -55, at: t0.addingTimeInterval(110)))
        let secondID = try #require(firstAttemptUnlockID(in: effects))
        engine.handle(.unlockCompleted(attemptID: secondID, success: true, at: t0.addingTimeInterval(111)))
        engine.handle(.screenUnlocked(at: t0.addingTimeInterval(112)))
        #expect(!engine.snapshot.typedPasswordDidNotUnlock)
    }
}
