import Foundation

/// How strong the iPhone's signal is while someone uses this Mac. This is everything ProxLock keeps
/// about it: how often each strength was seen, and for how long in total. It holds no times, no device
/// and no order of events.
public struct LearnedSignal: Codable, Equatable, Sendable {
    public static let dbmRange: ClosedRange<Int> = -100 ... -35
    /// Counts are halved here, so a new desk or iPhone case outweighs old habits after a while.
    static let secondsBeforeHalving: TimeInterval = 40 * 60 * 60
    private static let largestCount = 10_000_000

    public private(set) var counts: [Int: Int]
    public private(set) var activeSeconds: TimeInterval

    public init(counts: [Int: Int] = [:], activeSeconds: TimeInterval = 0) {
        self.counts = counts
            .filter { Self.dbmRange.contains($0.key) && $0.value > 0 }
            .mapValues { min($0, Self.largestCount) }
        self.activeSeconds = max(0, activeSeconds)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            counts: try c.decode([Int: Int].self, forKey: .counts),
            activeSeconds: try c.decode(TimeInterval.self, forKey: .activeSeconds)
        )
    }

    mutating func addSample(_ dbm: Int) {
        guard Self.dbmRange.contains(dbm) else { return }
        counts[dbm, default: 0] += 1
    }

    mutating func addActiveTime(_ seconds: TimeInterval) {
        activeSeconds += seconds
        if activeSeconds >= Self.secondsBeforeHalving {
            activeSeconds /= 2
            counts = counts.mapValues { $0 / 2 }.filter { $0.value > 0 }
        }
    }
}

/// Decides which readings count as "using this Mac". The app calls `observe` every second.
public struct SignalLearner: Sendable {
    /// A connected iPhone is read every 2 seconds, so this allows for one missed reading.
    static let maxSampleAge: TimeInterval = 5
    /// A longer pause between two observations was not spent using the Mac.
    static let maxTickGap: TimeInterval = 2.5

    public private(set) var learned: LearnedSignal
    // Only in memory, to count each reading and each second once.
    private var lastCountedSampleAt: Date?
    private var lastActiveTickAt: Date?

    public init(learned: LearnedSignal = LearnedSignal()) {
        self.learned = learned
    }

    /// Returns whether anything was added.
    @discardableResult
    public mutating func observe(
        _ snapshot: ProxLockSnapshot,
        sessionState: ScreenSessionState,
        isDisplayAsleep: Bool,
        userIdleSeconds: TimeInterval,
        at now: Date
    ) -> Bool {
        guard sessionState == .unlocked, !isDisplayAsleep,
              userIdleSeconds < snapshot.config.activityGuardWindowSeconds,
              snapshot.config.selectedDeviceID != nil,
              snapshot.bluetoothState == .poweredOn,
              Self.isMonitoringUnlockedMac(snapshot.state),
              let rssi = snapshot.rawRssi, LearnedSignal.dbmRange.contains(rssi),
              let sampledAt = snapshot.lastValidSampleAt,
              (0..<Self.maxSampleAge).contains(now.timeIntervalSince(sampledAt)) else {
            lastActiveTickAt = nil
            return false
        }
        if let last = lastActiveTickAt {
            let elapsed = now.timeIntervalSince(last)
            if (0...Self.maxTickGap).contains(elapsed) { learned.addActiveTime(elapsed) }
        }
        lastActiveTickAt = now
        if sampledAt != lastCountedSampleAt {
            learned.addSample(rssi)
            lastCountedSampleAt = sampledAt
        }
        return true
    }

    public mutating func reset() {
        self = SignalLearner()
    }

    private static func isMonitoringUnlockedMac(_ state: ProxLockState) -> Bool {
        switch state {
        case .scanning, .presentUnlocked, .awayGrace: return true
        case .unconfigured, .paused, .lockedByProxLock, .lockedManually, .unlocking, .unlockCooldown: return false
        }
    }
}
