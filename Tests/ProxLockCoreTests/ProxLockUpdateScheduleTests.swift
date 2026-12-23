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

    @Test("Restarts only while the Mac is unlocked and in use, and nothing would be lost")
    func restartMoments() {
        func canRestart(_ state: ProxLockState, _ session: ScreenSessionState = .unlocked, idle: TimeInterval = 2) -> Bool {
            ProxLockUpdateSchedule.canRestart(engineState: state, sessionState: session, userIdleSeconds: idle)
        }
        #expect(canRestart(.presentUnlocked))
        #expect(canRestart(.unconfigured))

        #expect(!canRestart(.presentUnlocked, idle: 30))
        for session in [ScreenSessionState.locked, .offConsole, .unknown] {
            #expect(!canRestart(.presentUnlocked, session))
        }
        let unsafe: [ProxLockState] = [
            .paused(until: nil), .paused(until: start), .scanning, .awayGrace(since: start), .lockedByProxLock,
            .lockedManually, .unlocking(attemptAt: start), .unlockCooldown(until: start)
        ]
        for state in unsafe {
            #expect(!canRestart(state), "\(state)")
        }
    }
}
