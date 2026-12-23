import Foundation

public enum ProxLockState: Equatable, Sendable {
    case unconfigured
    case paused(until: Date?)
    case scanning
    case presentUnlocked
    case awayGrace(since: Date)
    case lockedByProxLock
    case lockedManually
    case unlocking(attemptAt: Date)
    case unlockCooldown(until: Date)
}

public enum BluetoothPowerState: String, Equatable, Sendable {
    case unknown
    case resetting
    case unsupported
    case unauthorized
    case poweredOff
    case poweredOn
}

public enum ScanMode: Equatable, Sendable {
    case stopped
    case active
    case lowPowerBackoff
    case reconnect
}

public enum ScreenSessionState: Equatable, Sendable {
    case unlocked
    case locked
    case offConsole
    case unknown
}

public enum TargetPairingState: Equatable, Sendable {
    case unconfigured
    case checking
    case paired
    case unpaired
    case unverified(String)
}

public enum ProxLockEvent: Equatable, Sendable {
    case configureDevice(id: UUID?, name: String?, at: Date)
    case updateSelectedDeviceName(id: UUID, name: String)
    case markDeviceBonded(id: UUID)
    case clearDeviceBond(id: UUID)
    case updateConfig(ProxLockConfig, at: Date)
    case thresholdDragChanged(isActive: Bool)
    case pause(until: Date?, at: Date)
    case resume(at: Date, sessionState: ScreenSessionState)
    case rssiSample(rssi: Int, at: Date)
    case tick(at: Date, userIdleSeconds: TimeInterval, sessionState: ScreenSessionState)
    case screenLocked(at: Date)
    case screenUnlocked(at: Date)
    case unlockCompleted(attemptID: UUID, success: Bool, at: Date)
    case lockFailed(at: Date)
    case passwordUpdated(at: Date)
    case bluetoothStateChanged(BluetoothPowerState, at: Date)
    case systemWillSleep(at: Date)
    case systemDidWake(at: Date, sessionState: ScreenSessionState)
}

public enum ProxLockEffect: Equatable, Sendable {
    case lockScreen(WalkAwayAction)
    case attemptUnlock(attemptID: UUID)
    case abortUnlock
    case setScanMode(ScanMode)
}

public struct DiscoveredBleDevice: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int?
    public let isAppleDevice: Bool
    public let isConnected: Bool
    public let lastSeenAt: Date
    public let modelIdentifier: String?
    public let continuityCategory: String?
    public let isNamedDevice: Bool
    public let isBonded: Bool

    public init(
        id: UUID,
        name: String,
        rssi: Int?,
        isAppleDevice: Bool,
        isConnected: Bool,
        lastSeenAt: Date,
        modelIdentifier: String? = nil,
        continuityCategory: String? = nil,
        isNamedDevice: Bool = false,
        isBonded: Bool = false
    ) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.isAppleDevice = isAppleDevice
        self.isConnected = isConnected
        self.lastSeenAt = lastSeenAt
        self.modelIdentifier = modelIdentifier
        self.continuityCategory = continuityCategory
        self.isNamedDevice = isNamedDevice
        self.isBonded = isBonded
    }
}

public struct ProxLockSnapshot: Equatable, Sendable {
    public let state: ProxLockState
    public let rawRssi: Int?
    public let smoothedRssi: Double?
    public let lastValidSampleAt: Date?
    public let bluetoothState: BluetoothPowerState
    public let scanMode: ScanMode
    public let manualLockAwaitingDeparture: Bool
    public let requireDepartureBeforeNextUnlock: Bool
    public let consecutiveUnconfirmedUnlockAttempts: Int
    public let isAutoUnlockLockedOut: Bool
    public let isActivitySuppressed: Bool
    public let typedPasswordDidNotUnlock: Bool
    public let config: ProxLockConfig

    public init(
        state: ProxLockState,
        rawRssi: Int?,
        smoothedRssi: Double?,
        lastValidSampleAt: Date?,
        bluetoothState: BluetoothPowerState,
        scanMode: ScanMode,
        manualLockAwaitingDeparture: Bool,
        requireDepartureBeforeNextUnlock: Bool,
        consecutiveUnconfirmedUnlockAttempts: Int,
        isAutoUnlockLockedOut: Bool,
        isActivitySuppressed: Bool,
        typedPasswordDidNotUnlock: Bool = false,
        config: ProxLockConfig
    ) {
        self.state = state
        self.rawRssi = rawRssi
        self.smoothedRssi = smoothedRssi
        self.lastValidSampleAt = lastValidSampleAt
        self.bluetoothState = bluetoothState
        self.scanMode = scanMode
        self.manualLockAwaitingDeparture = manualLockAwaitingDeparture
        self.requireDepartureBeforeNextUnlock = requireDepartureBeforeNextUnlock
        self.consecutiveUnconfirmedUnlockAttempts = consecutiveUnconfirmedUnlockAttempts
        self.isAutoUnlockLockedOut = isAutoUnlockLockedOut
        self.isActivitySuppressed = isActivitySuppressed
        self.typedPasswordDidNotUnlock = typedPasswordDidNotUnlock
        self.config = config
    }
}
