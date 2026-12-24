import Foundation

public enum WalkAwayAction: String, Codable, Equatable, Sendable, CaseIterable {
    case instantLockAndSleep
    case screensaver
}

public struct ProxLockConfig: Codable, Equatable, Sendable {
    public static let lockThresholdRange: ClosedRange<Int> = -95 ... -50
    public static let unlockThresholdRange: ClosedRange<Int> = -90 ... -40
    public static let minimumHysteresisGap: Int = 5
    public static let lockDelayRange: ClosedRange<TimeInterval> = 1.0 ... 30.0
    public static let signalLossTimeoutRange: ClosedRange<TimeInterval> = 5.0 ... 600.0
    public static let defaultSignalLossTimeoutSeconds: TimeInterval = 60.0
    public static let legacyV1DefaultSignalLossTimeoutSeconds: TimeInterval = 15.0
    public static let currentSchemaVersion: Int = 2
    public static let activityGuardWindowRange: ClosedRange<TimeInterval> = 1.0 ... 60.0
    public static let unlockCooldownRange: ClosedRange<TimeInterval> = 3.0 ... 120.0
    public static let unlockAttemptTimeoutRange: ClosedRange<TimeInterval> = 3.0 ... 30.0
    public static let departureConfirmationRange: ClosedRange<TimeInterval> = 0.0 ... 30.0
    public static let maxConsecutiveFailedUnlockRange: ClosedRange<Int> = 1 ... 5
    public static let emaAlphaRange: ClosedRange<Double> = 0.05 ... 1.0

    public private(set) var schemaVersion: Int
    public private(set) var lockThreshold: Int
    public private(set) var unlockThreshold: Int
    public private(set) var lockDelaySeconds: TimeInterval
    public private(set) var signalLossTimeoutSeconds: TimeInterval
    public var activityGuardEnabled: Bool
    public private(set) var activityGuardWindowSeconds: TimeInterval
    public var manualLockGuardEnabled: Bool
    public var walkAwayAction: WalkAwayAction
    public private(set) var unlockCooldownSeconds: TimeInterval
    public private(set) var unlockAttemptTimeoutSeconds: TimeInterval
    public private(set) var departureConfirmationSeconds: TimeInterval
    public private(set) var maxConsecutiveFailedUnlockAttempts: Int
    public private(set) var emaAlpha: Double
    public var selectedDeviceID: UUID? {
        didSet {
            if selectedDeviceID == nil || bondedDeviceID != selectedDeviceID {
                bondedDeviceID = nil
            }
        }
    }
    public var selectedDeviceName: String?
    public private(set) var bondedDeviceID: UUID?

    public var isSelectedDeviceBonded: Bool {
        selectedDeviceID != nil && bondedDeviceID == selectedDeviceID
    }

    public mutating func setBondedDeviceID(_ id: UUID?) {
        if let id, selectedDeviceID == id {
            bondedDeviceID = id
        } else {
            bondedDeviceID = nil
        }
    }

    public init(
        schemaVersion: Int = ProxLockConfig.currentSchemaVersion,
        lockThreshold: Int = -75,
        unlockThreshold: Int = -65,
        lockDelaySeconds: TimeInterval = 3.0,
        signalLossTimeoutSeconds: TimeInterval = ProxLockConfig.defaultSignalLossTimeoutSeconds,
        activityGuardEnabled: Bool = true,
        activityGuardWindowSeconds: TimeInterval = 5.0,
        manualLockGuardEnabled: Bool = true,
        walkAwayAction: WalkAwayAction = .instantLockAndSleep,
        unlockCooldownSeconds: TimeInterval = 10.0,
        unlockAttemptTimeoutSeconds: TimeInterval = 8.0,
        departureConfirmationSeconds: TimeInterval = 3.0,
        maxConsecutiveFailedUnlockAttempts: Int = 2,
        emaAlpha: Double = 0.35,
        selectedDeviceID: UUID? = nil,
        selectedDeviceName: String? = nil,
        bondedDeviceID: UUID? = nil
    ) {
        let clampedLock = Self.clamp(lockThreshold, to: Self.lockThresholdRange)
        let clampedUnlock = Self.clamp(unlockThreshold, to: Self.unlockThresholdRange)
        let (safeLock, safeUnlock) = Self.enforceHysteresis(lock: clampedLock, unlock: clampedUnlock, preferLock: true)

        self.schemaVersion = max(1, schemaVersion)
        self.lockThreshold = safeLock
        self.unlockThreshold = safeUnlock
        self.lockDelaySeconds = Self.clamp(lockDelaySeconds, to: Self.lockDelayRange)
        self.signalLossTimeoutSeconds = Self.clamp(signalLossTimeoutSeconds, to: Self.signalLossTimeoutRange)
        self.activityGuardEnabled = activityGuardEnabled
        self.activityGuardWindowSeconds = Self.clamp(activityGuardWindowSeconds, to: Self.activityGuardWindowRange)
        self.manualLockGuardEnabled = manualLockGuardEnabled
        self.walkAwayAction = walkAwayAction
        self.unlockCooldownSeconds = Self.clamp(unlockCooldownSeconds, to: Self.unlockCooldownRange)
        self.unlockAttemptTimeoutSeconds = Self.clamp(unlockAttemptTimeoutSeconds, to: Self.unlockAttemptTimeoutRange)
        self.departureConfirmationSeconds = Self.clamp(departureConfirmationSeconds, to: Self.departureConfirmationRange)
        self.maxConsecutiveFailedUnlockAttempts = Self.clamp(
            maxConsecutiveFailedUnlockAttempts,
            to: Self.maxConsecutiveFailedUnlockRange
        )
        self.emaAlpha = Self.clamp(emaAlpha, to: Self.emaAlphaRange)
        self.selectedDeviceID = selectedDeviceID
        self.selectedDeviceName = selectedDeviceName
        self.bondedDeviceID = (selectedDeviceID != nil && bondedDeviceID == selectedDeviceID) ? bondedDeviceID : nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedSchema = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        let lock = try c.decodeIfPresent(Int.self, forKey: .lockThreshold) ?? -75
        let unlock = try c.decodeIfPresent(Int.self, forKey: .unlockThreshold) ?? -65
        let lockDelay = try c.decodeIfPresent(TimeInterval.self, forKey: .lockDelaySeconds) ?? 3.0
        var signalLoss = try c.decodeIfPresent(TimeInterval.self, forKey: .signalLossTimeoutSeconds) ?? Self.defaultSignalLossTimeoutSeconds
        if decodedSchema < Self.currentSchemaVersion, signalLoss == Self.legacyV1DefaultSignalLossTimeoutSeconds {
            signalLoss = Self.defaultSignalLossTimeoutSeconds
        }
        let activityGuard = try c.decodeIfPresent(Bool.self, forKey: .activityGuardEnabled) ?? true
        let activityWindow = try c.decodeIfPresent(TimeInterval.self, forKey: .activityGuardWindowSeconds) ?? 5.0
        let manualGuard = try c.decodeIfPresent(Bool.self, forKey: .manualLockGuardEnabled) ?? true
        let walkAway = try c.decodeIfPresent(WalkAwayAction.self, forKey: .walkAwayAction) ?? .instantLockAndSleep
        let cooldown = try c.decodeIfPresent(TimeInterval.self, forKey: .unlockCooldownSeconds) ?? 10.0
        let attemptTimeout = try c.decodeIfPresent(TimeInterval.self, forKey: .unlockAttemptTimeoutSeconds) ?? 8.0
        let departureConfirm = try c.decodeIfPresent(TimeInterval.self, forKey: .departureConfirmationSeconds) ?? 3.0
        let maxFailedAttempts = try c.decodeIfPresent(Int.self, forKey: .maxConsecutiveFailedUnlockAttempts) ?? 2
        let alpha = try c.decodeIfPresent(Double.self, forKey: .emaAlpha) ?? 0.35
        let deviceID = try c.decodeIfPresent(UUID.self, forKey: .selectedDeviceID)
        let deviceName = try c.decodeIfPresent(String.self, forKey: .selectedDeviceName)
        let bondedID = try c.decodeIfPresent(UUID.self, forKey: .bondedDeviceID)

        self.init(
            schemaVersion: Self.currentSchemaVersion,
            lockThreshold: lock,
            unlockThreshold: unlock,
            lockDelaySeconds: lockDelay,
            signalLossTimeoutSeconds: signalLoss,
            activityGuardEnabled: activityGuard,
            activityGuardWindowSeconds: activityWindow,
            manualLockGuardEnabled: manualGuard,
            walkAwayAction: walkAway,
            unlockCooldownSeconds: cooldown,
            unlockAttemptTimeoutSeconds: attemptTimeout,
            departureConfirmationSeconds: departureConfirm,
            maxConsecutiveFailedUnlockAttempts: maxFailedAttempts,
            emaAlpha: alpha,
            selectedDeviceID: deviceID,
            selectedDeviceName: deviceName,
            bondedDeviceID: bondedID
        )
    }

    public mutating func setLockThreshold(_ value: Int) {
        let clamped = Self.clamp(value, to: Self.lockThresholdRange)
        let (safeLock, safeUnlock) = Self.enforceHysteresis(lock: clamped, unlock: unlockThreshold, preferLock: true)
        lockThreshold = safeLock
        unlockThreshold = safeUnlock
    }

    public mutating func setUnlockThreshold(_ value: Int) {
        let clamped = Self.clamp(value, to: Self.unlockThresholdRange)
        let (safeLock, safeUnlock) = Self.enforceHysteresis(lock: lockThreshold, unlock: clamped, preferLock: false)
        lockThreshold = safeLock
        unlockThreshold = safeUnlock
    }

    /// Moves both limits together. Stops where the first of them reaches the end of its range, so
    /// their distance never changes.
    public mutating func shiftThresholds(by delta: Int) {
        let lowest = max(
            Self.lockThresholdRange.lowerBound - lockThreshold,
            Self.unlockThresholdRange.lowerBound - unlockThreshold
        )
        let highest = min(
            Self.lockThresholdRange.upperBound - lockThreshold,
            Self.unlockThresholdRange.upperBound - unlockThreshold
        )
        let shift = Self.clamp(delta, to: lowest ... highest)
        lockThreshold += shift
        unlockThreshold += shift
    }

    public mutating func setLockDelaySeconds(_ value: TimeInterval) {
        lockDelaySeconds = Self.clamp(value, to: Self.lockDelayRange)
    }

    public mutating func setSignalLossTimeoutSeconds(_ value: TimeInterval) {
        signalLossTimeoutSeconds = Self.clamp(value, to: Self.signalLossTimeoutRange)
    }

    public mutating func setActivityGuardWindowSeconds(_ value: TimeInterval) {
        activityGuardWindowSeconds = Self.clamp(value, to: Self.activityGuardWindowRange)
    }

    public mutating func setUnlockCooldownSeconds(_ value: TimeInterval) {
        unlockCooldownSeconds = Self.clamp(value, to: Self.unlockCooldownRange)
    }

    public mutating func setUnlockAttemptTimeoutSeconds(_ value: TimeInterval) {
        unlockAttemptTimeoutSeconds = Self.clamp(value, to: Self.unlockAttemptTimeoutRange)
    }

    public mutating func setDepartureConfirmationSeconds(_ value: TimeInterval) {
        departureConfirmationSeconds = Self.clamp(value, to: Self.departureConfirmationRange)
    }

    public mutating func setMaxConsecutiveFailedUnlockAttempts(_ value: Int) {
        maxConsecutiveFailedUnlockAttempts = Self.clamp(value, to: Self.maxConsecutiveFailedUnlockRange)
    }

    public mutating func setEmaAlpha(_ value: Double) {
        emaAlpha = Self.clamp(value, to: Self.emaAlphaRange)
    }

    private static func enforceHysteresis(lock: Int, unlock: Int, preferLock: Bool) -> (Int, Int) {
        var safeLock = clamp(lock, to: lockThresholdRange)
        var safeUnlock = clamp(unlock, to: unlockThresholdRange)

        if safeUnlock < safeLock + minimumHysteresisGap {
            if preferLock {
                safeUnlock = clamp(safeLock + minimumHysteresisGap, to: unlockThresholdRange)
                if safeUnlock < safeLock + minimumHysteresisGap {
                    safeLock = safeUnlock - minimumHysteresisGap
                }
            } else {
                safeLock = clamp(safeUnlock - minimumHysteresisGap, to: lockThresholdRange)
                if safeUnlock < safeLock + minimumHysteresisGap {
                    safeUnlock = safeLock + minimumHysteresisGap
                }
            }
        }
        return (safeLock, safeUnlock)
    }

    private static func clamp<T: Comparable>(_ value: T, to range: ClosedRange<T>) -> T {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
