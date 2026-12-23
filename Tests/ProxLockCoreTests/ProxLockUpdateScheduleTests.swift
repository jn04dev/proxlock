import Foundation
import Testing
@testable import ProxLockCore

@Suite("ProxLockUpdateSchedule")
struct ProxLockUpdateScheduleTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let release = ProxLockReleaseManifest(
        version: "9.0.0", build: 900, minMacOS: "14.0", arch: "arm64",
        sha256: String(repeating: "a", count: 64), sizeBytes: 2_000_000,
        downloadUrl: "https://github.com/jn04dev/proxlock/releases/download/proxlock-v9.0.0/ProxLock-v9.0.0-arm64.zip"
    )

    @Test("Checks shortly after launch, then every 6 hours")
    func checksRegularly() {
        var schedule = ProxLockUpdateSchedule(startingAt: start)
        var checks: [Int] = []
        for second in 0...(13 * 3600) {
            let now = start.addingTimeInterval(TimeInterval(second))
            switch schedule.nextAction(at: now, state: .upToDate, installsAutomatically: true, canRestart: true) {
            case .check: checks.append(second)
            case .install: Issue.record("There is nothing to install")
            case nil: break
            }
        }
        #expect(checks == [5, 5 + 6 * 3600, 5 + 12 * 3600])
    }

    @Test("Installs only an available update, only when switched on, and only when a restart is fine")
    func installsOnlyWhenAllowed() {
        func action(_ state: ProxLockUpdateState, on: Bool, canRestart: Bool) -> ProxLockUpdateSchedule.Action? {
            var schedule = ProxLockUpdateSchedule(startingAt: start)
            return schedule.nextAction(at: start, state: state, installsAutomatically: on, canRestart: canRestart)
        }
        #expect(action(.available(release), on: true, canRestart: true) == .install(release))
        #expect(action(.available(release), on: false, canRestart: true) == nil)
        #expect(action(.available(release), on: true, canRestart: false) == nil)
        for state in [ProxLockUpdateState.idle, .upToDate, .failed("Signature mismatch")] {
            #expect(action(state, on: true, canRestart: true) == nil)
        }
    }

    @Test("Waits for a good moment, then leaves an hour between attempts")
    func retriesHourly() {
        var schedule = ProxLockUpdateSchedule(startingAt: start)
        _ = schedule.nextAction(at: start.addingTimeInterval(5), state: .idle, installsAutomatically: true, canRestart: false)
        var installs: [Int] = []
        for second in 6...9000 {
            let action = schedule.nextAction(
                at: start.addingTimeInterval(TimeInterval(second)), state: .available(release),
                installsAutomatically: true, canRestart: second >= 100
            )
            if action == .install(release) { installs.append(second) }
        }
        #expect(installs == [100, 100 + 3600, 100 + 7200])
    }

    private func canRestart(
        _ state: ProxLockState = .presentUnlocked,
        session: ScreenSessionState = .unlocked,
        idle: TimeInterval = 2,
        bluetooth: BluetoothPowerState = .poweredOn,
        deviceID: UUID? = UUID(),
        raw: Int? = -60,
        smoothed: Double? = -60,
        sampleAge: TimeInterval? = 1
    ) -> Bool {
        let snapshot = ProxLockSnapshot(
            state: state, rawRssi: raw, smoothedRssi: smoothed,
            lastValidSampleAt: sampleAge.map { start.addingTimeInterval(-$0) },
            bluetoothState: bluetooth, scanMode: .active, manualLockAwaitingDeparture: false,
            requireDepartureBeforeNextUnlock: false, consecutiveUnconfirmedUnlockAttempts: 0,
            isAutoUnlockLockedOut: false, isActivitySuppressed: false,
            config: ProxLockConfig(lockThreshold: -75, unlockThreshold: -65, selectedDeviceID: deviceID)
        )
        return ProxLockUpdateSchedule.canRestart(snapshot: snapshot, sessionState: session, userIdleSeconds: idle, at: start)
    }

    @Test("Restarts only while the Mac is unlocked and in use, and nothing would be lost")
    func restartMoments() {
        #expect(canRestart())

        #expect(!canRestart(idle: 30))
        for session in [ScreenSessionState.locked, .offConsole, .unknown] {
            #expect(!canRestart(session: session))
        }
        let unsafe: [ProxLockState] = [
            .unconfigured, .paused(until: nil), .paused(until: start), .scanning, .awayGrace(since: start),
            .lockedByProxLock, .lockedManually, .unlocking(attemptAt: start), .unlockCooldown(until: start)
        ]
        for state in unsafe {
            #expect(!canRestart(state), "\(state)")
        }
    }

    @Test("Restarts only while Bluetooth shows the iPhone nearby right now")
    func restartNeedsLivePresence() {
        for bluetooth in [BluetoothPowerState.unknown, .resetting, .unsupported, .unauthorized, .poweredOff] {
            #expect(!canRestart(bluetooth: bluetooth), "\(bluetooth)")
        }
        #expect(!canRestart(deviceID: nil))

        #expect(!canRestart(raw: nil, smoothed: nil, sampleAge: nil))
        #expect(canRestart(sampleAge: 4.9))
        #expect(!canRestart(sampleAge: 5))
        #expect(!canRestart(sampleAge: -1)) // the clock was set back

        #expect(canRestart(raw: -75, smoothed: -75))
        #expect(!canRestart(raw: -76, smoothed: -60))
        #expect(!canRestart(raw: -60, smoothed: -75.5))
    }

    @Test("The engine still says present after Bluetooth goes off, but no restart follows")
    func bluetoothOffBlocksRestart() {
        var engine = ProxLockEngine(
            config: ProxLockConfig(selectedDeviceID: UUID()), initialSessionState: .unlocked,
            initialBluetoothState: .poweredOn, now: start
        )
        func canRestart() -> Bool {
            ProxLockUpdateSchedule.canRestart(snapshot: engine.snapshot, sessionState: .unlocked, userIdleSeconds: 2, at: start)
        }
        engine.handle(.rssiSample(rssi: -58, at: start))
        #expect(canRestart())
        engine.handle(.bluetoothStateChanged(.poweredOff, at: start))
        #expect(engine.state == .presentUnlocked)
        #expect(!canRestart())
    }
}
