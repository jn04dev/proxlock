import Foundation

/// Decides when ProxLock checks for updates and installs them by itself. It has no clock, network or
/// timer of its own: the app calls `nextAction` every second.
public struct ProxLockUpdateSchedule: Sendable {
    public enum Action: Equatable, Sendable {
        case check
        case install(ProxLockReleaseManifest)
    }

    public static let firstCheckDelay: TimeInterval = 5
    public static let checkInterval: TimeInterval = 6 * 60 * 60
    public static let installRetryDelay: TimeInterval = 60 * 60
    public static let maxIdleSecondsForRestart: TimeInterval = 30

    private var nextCheckAt: Date
    private var nextInstallAt: Date = .distantPast

    public init(startingAt now: Date) {
        nextCheckAt = now.addingTimeInterval(Self.firstCheckDelay)
    }

    /// The caller must not ask while a check or an install is running.
    public mutating func nextAction(
        at now: Date,
        state: ProxLockUpdateState,
        installsAutomatically: Bool,
        canRestart: @autoclosure () -> Bool
    ) -> Action? {
        if now >= nextCheckAt {
            nextCheckAt = now.addingTimeInterval(Self.checkInterval)
            return .check
        }
        if installsAutomatically, case .available(let release) = state, now >= nextInstallAt, canRestart() {
            nextInstallAt = now.addingTimeInterval(Self.installRetryDelay)
            return .install(release)
        }
        return nil
    }

    /// Whether ProxLock can restart without being asked. A restart forgets a pause, and a new instance
    /// must see the iPhone once before it can notice it leaving. So the Mac has to be unlocked and in
    /// use, with the iPhone nearby or none set up.
    public static func canRestart(
        engineState: ProxLockState,
        sessionState: ScreenSessionState,
        userIdleSeconds: TimeInterval
    ) -> Bool {
        guard sessionState == .unlocked, userIdleSeconds < maxIdleSecondsForRestart else { return false }
        switch engineState {
        case .presentUnlocked, .unconfigured:
            return true
        case .paused, .scanning, .awayGrace, .lockedByProxLock, .lockedManually, .unlocking, .unlockCooldown:
            return false
        }
    }
}
