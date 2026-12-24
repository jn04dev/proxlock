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
    /// A connected iPhone is read every 2 seconds, so this allows for one missed reading.
    public static let maxSampleAgeForRestart: TimeInterval = 5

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
    /// use, and the iPhone has to be nearby right now. The engine keeps `.presentUnlocked` when
    /// Bluetooth goes off, so the state alone does not prove that.
    public static func canRestart(
        snapshot: ProxLockSnapshot,
        sessionState: ScreenSessionState,
        userIdleSeconds: TimeInterval,
        at now: Date
    ) -> Bool {
        guard sessionState == .unlocked,
              userIdleSeconds < maxIdleSecondsForRestart,
              snapshot.state == .presentUnlocked,
              snapshot.bluetoothState == .poweredOn,
              snapshot.config.selectedDeviceID != nil,
              let rawRssi = snapshot.rawRssi,
              let smoothedRssi = snapshot.smoothedRssi,
              let sampledAt = snapshot.lastValidSampleAt else {
            return false
        }
        let sampleAge = now.timeIntervalSince(sampledAt)
        let lockThreshold = Double(snapshot.config.activeThresholds(at: now).lock)
        return sampleAge >= 0 && sampleAge < maxSampleAgeForRestart
            && Double(rawRssi) >= lockThreshold && smoothedRssi >= lockThreshold
    }
}
