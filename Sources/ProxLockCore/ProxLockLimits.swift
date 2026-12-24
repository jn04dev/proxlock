import Foundation

/// A lock limit and an unlock limit that always obey `ProxLockConfig`'s ranges and minimum gap.
public struct ProxLockLimits: Equatable, Sendable {
    public private(set) var lock: Int
    public private(set) var unlock: Int

    public init(lock: Int, unlock: Int) {
        (self.lock, self.unlock) = Self.enforceGap(lock: lock, unlock: unlock, preferLock: true)
    }

    public mutating func setLock(_ value: Int) {
        (lock, unlock) = Self.enforceGap(lock: value, unlock: unlock, preferLock: true)
    }

    public mutating func setUnlock(_ value: Int) {
        (lock, unlock) = Self.enforceGap(lock: lock, unlock: value, preferLock: false)
    }

    /// Moves both limits together. Stops where the first of them reaches the end of its range, so
    /// their distance never changes.
    public mutating func shift(by delta: Int) {
        let lockRange = ProxLockConfig.lockThresholdRange
        let unlockRange = ProxLockConfig.unlockThresholdRange
        let lowest = max(lockRange.lowerBound - lock, unlockRange.lowerBound - unlock)
        let highest = min(lockRange.upperBound - lock, unlockRange.upperBound - unlock)
        let shift = min(max(delta, lowest), highest)
        lock += shift
        unlock += shift
    }

    private static func enforceGap(lock: Int, unlock: Int, preferLock: Bool) -> (Int, Int) {
        let gap = ProxLockConfig.minimumHysteresisGap
        var safeLock = clamp(lock, to: ProxLockConfig.lockThresholdRange)
        var safeUnlock = clamp(unlock, to: ProxLockConfig.unlockThresholdRange)

        if safeUnlock < safeLock + gap {
            if preferLock {
                safeUnlock = clamp(safeLock + gap, to: ProxLockConfig.unlockThresholdRange)
                safeLock = min(safeLock, safeUnlock - gap)
            } else {
                safeLock = clamp(safeUnlock - gap, to: ProxLockConfig.lockThresholdRange)
                safeUnlock = max(safeUnlock, safeLock + gap)
            }
        }
        return (safeLock, safeUnlock)
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

/// Which pair of limits is meant when different limits apply at different times.
public enum LimitsWindow: Equatable, Sendable, CaseIterable {
    /// The chosen days and hours, shown as "Work hours".
    case scheduled
    /// The normal limits. They apply at all other times, and always while the schedule is off.
    case normal
}

extension ProxLockConfig {
    public func limits(in window: LimitsWindow) -> ProxLockLimits {
        switch window {
        case .normal: return ProxLockLimits(lock: lockThreshold, unlock: unlockThreshold)
        case .scheduled: return ProxLockLimits(lock: scheduleLockThreshold, unlock: scheduleUnlockThreshold)
        }
    }

    public func activeWindow(at date: Date, calendar: Calendar = .current) -> LimitsWindow {
        isScheduledTime(date, calendar: calendar) ? .scheduled : .normal
    }

    /// The limits that apply at a moment.
    public func activeThresholds(
        at date: Date,
        calendar: Calendar = .current
    ) -> (lock: Int, unlock: Int, isScheduledWindow: Bool) {
        let window = activeWindow(at: date, calendar: calendar)
        let limits = limits(in: window)
        return (limits.lock, limits.unlock, window == .scheduled)
    }

    /// The start is included and the end is not. A window that ends at or before its start runs past
    /// midnight and belongs to the day it starts on, so 22:00 to 6:00 on Monday includes Tuesday at 2:00.
    /// With the same start and end it lasts 24 hours from the start of each chosen day.
    private func isScheduledTime(_ date: Date, calendar: Calendar) -> Bool {
        guard scheduleEnabled else { return false }
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday, let hour = parts.hour, let minute = parts.minute else { return false }
        let today = (weekday + 5) % 7 + 1 // Calendar counts from Sunday = 1, ISO from Monday = 1
        let yesterday = today == 1 ? 7 : today - 1
        let minutes = hour * 60 + minute

        if scheduleStartMinutes < scheduleEndMinutes {
            return scheduleDays.contains(today) && (scheduleStartMinutes..<scheduleEndMinutes).contains(minutes)
        }
        return (scheduleDays.contains(today) && minutes >= scheduleStartMinutes)
            || (scheduleDays.contains(yesterday) && minutes < scheduleEndMinutes)
    }
}
