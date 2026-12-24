import Foundation

public struct ProxLockEngine: Sendable {
    private enum LockedOrigin: Equatable, Sendable {
        case proxLock
        case manual
    }

    private static let lockAttributionWindowSeconds: TimeInterval = 5.0
    /// macOS can lock up to 5 seconds after the screen saver starts, and ProxLock waits 8 seconds for it.
    private static let screenSaverLockAttributionWindowSeconds: TimeInterval = 10.0
    private static let lockFailureRetryBackoffSeconds: TimeInterval = 30.0
    public static let backoffResumeGraceSeconds: TimeInterval = 10.0
    public static let backoffFreshSampleWindowSeconds: TimeInterval = 5.0
    /// macOS unlocks within a second or two of the right password, so a later unlock was done by hand.
    static let typedPasswordUnlockWindowSeconds: TimeInterval = 4.0

    public private(set) var config: ProxLockConfig
    public private(set) var state: ProxLockState
    public private(set) var rssiFilter: RssiFilter
    public private(set) var bluetoothState: BluetoothPowerState
    public private(set) var scanMode: ScanMode
    public private(set) var isSystemSleeping: Bool
    public private(set) var sessionState: ScreenSessionState
    public private(set) var manualLockAwaitingDeparture: Bool
    public private(set) var requireDepartureBeforeNextUnlock: Bool
    public private(set) var consecutiveUnconfirmedUnlockAttempts: Int
    public private(set) var isActivitySuppressed: Bool
    /// A lock or unlock limit is being dragged, so ProxLock must not lock on the old limits.
    public private(set) var isThresholdDragActive = false
    /// ProxLock typed the saved password but the Mac was then unlocked by hand. Kept until the
    /// password is updated or an unlock works, because the popover can't be opened while locked.
    public private(set) var typedPasswordDidNotUnlock = false

    private var passwordTypedAt: Date?
    private var lockedOrigin: LockedOrigin
    private var pendingProxLockAttributionUntil: Date?
    private var lockRetrySuppressedUntil: Date?
    private var signalReferenceTime: Date?
    private var activeUnlockAttemptID: UUID?
    private var departureBelowThresholdSince: Date?
    private var backoffResumeGraceUntil: Date?
    private let calendar: Calendar
    private var lastActiveThresholds: (lock: Int, unlock: Int, isScheduledWindow: Bool)?
    /// The strictest limits since the Mac was locked, once the clock has changed them.
    private var heldLimits: (lock: Int, unlock: Int)?

    public var isAutoUnlockLockedOut: Bool {
        consecutiveUnconfirmedUnlockAttempts >= config.maxConsecutiveFailedUnlockAttempts
    }

    public var activeAttemptID: UUID? {
        activeUnlockAttemptID
    }

    public init(
        config: ProxLockConfig = ProxLockConfig(),
        initialSessionState: ScreenSessionState = .unlocked,
        initialBluetoothState: BluetoothPowerState = .unknown,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.config = config
        self.calendar = calendar
        self.rssiFilter = RssiFilter(alpha: config.emaAlpha)
        self.bluetoothState = initialBluetoothState
        self.scanMode = .stopped
        self.isSystemSleeping = false
        self.sessionState = initialSessionState
        self.manualLockAwaitingDeparture = (initialSessionState != .unlocked) && config.manualLockGuardEnabled
        self.requireDepartureBeforeNextUnlock = false
        self.consecutiveUnconfirmedUnlockAttempts = 0
        self.isActivitySuppressed = false
        self.lockedOrigin = (initialSessionState != .unlocked) ? .manual : .proxLock
        self.pendingProxLockAttributionUntil = nil
        self.lockRetrySuppressedUntil = nil
        self.signalReferenceTime = now
        self.activeUnlockAttemptID = nil
        self.departureBelowThresholdSince = nil
        self.backoffResumeGraceUntil = nil

        if config.selectedDeviceID == nil {
            self.state = .unconfigured
        } else if initialSessionState != .unlocked {
            self.state = .lockedManually
        } else {
            self.state = .scanning
        }
    }

    public var snapshot: ProxLockSnapshot {
        ProxLockSnapshot(
            state: state,
            rawRssi: rssiFilter.rawRssi,
            smoothedRssi: rssiFilter.smoothedRssi,
            lastValidSampleAt: rssiFilter.lastValidSampleAt,
            bluetoothState: bluetoothState,
            scanMode: scanMode,
            manualLockAwaitingDeparture: manualLockAwaitingDeparture,
            requireDepartureBeforeNextUnlock: requireDepartureBeforeNextUnlock,
            consecutiveUnconfirmedUnlockAttempts: consecutiveUnconfirmedUnlockAttempts,
            isAutoUnlockLockedOut: isAutoUnlockLockedOut,
            isActivitySuppressed: isActivitySuppressed,
            typedPasswordDidNotUnlock: typedPasswordDidNotUnlock,
            config: config
        )
    }

    @discardableResult
    public mutating func handle(_ event: ProxLockEvent) -> [ProxLockEffect] {
        var effects: [ProxLockEffect] = []

        switch event {
        case let .configureDevice(id, name, now):
            handleConfigureDevice(id: id, name: name, at: now, effects: &effects)

        case let .updateSelectedDeviceName(id, name):
            handleUpdateSelectedDeviceName(id: id, name: name)

        case let .markDeviceBonded(id):
            handleMarkDeviceBonded(id: id)

        case let .clearDeviceBond(id):
            handleClearDeviceBond(id: id)

        case let .updateConfig(newConfig, now):
            handleUpdateConfig(newConfig, at: now, effects: &effects)

        case let .thresholdDragChanged(isActive):
            isThresholdDragActive = isActive

        case let .pause(until, _):
            handlePause(until: until, effects: &effects)

        case let .resume(now, newSessionState):
            handleResume(at: now, sessionState: newSessionState, effects: &effects)

        case let .rssiSample(rssi, now):
            handleRssiSample(rssi: rssi, at: now, effects: &effects)

        case let .tick(now, userIdleSeconds, newSessionState):
            handleTick(at: now, userIdleSeconds: userIdleSeconds, sessionState: newSessionState, effects: &effects)

        case let .screenLocked(now):
            handleScreenLocked(at: now, effects: &effects)

        case let .screenUnlocked(now):
            handleScreenUnlocked(at: now, effects: &effects)

        case let .unlockCompleted(attemptID, success, now):
            handleUnlockCompleted(attemptID: attemptID, success: success, at: now, effects: &effects)

        case let .lockFailed(now):
            handleLockFailed(at: now, effects: &effects)

        case let .passwordUpdated(now):
            handlePasswordUpdated(at: now, effects: &effects)

        case let .bluetoothStateChanged(newState, now):
            handleBluetoothStateChanged(newState, at: now, effects: &effects)

        case let .systemWillSleep(now):
            handleSystemWillSleep(at: now, effects: &effects)

        case let .systemDidWake(now, newSessionState):
            handleSystemDidWake(at: now, sessionState: newSessionState, effects: &effects)
        }

        return effects
    }

    // MARK: - Event Handlers

    private mutating func handleConfigureDevice(id: UUID?, name: String?, at now: Date, effects: inout [ProxLockEffect]) {
        let deviceChanged = config.selectedDeviceID != id
        if deviceChanged { heldLimits = nil }
        config.selectedDeviceID = id
        config.selectedDeviceName = name
        if id == nil || config.bondedDeviceID != id {
            config.setBondedDeviceID(nil)
        }

        if id == nil {
            abortIfUnlocking(&effects)
            rssiFilter.reset()
            manualLockAwaitingDeparture = false
            requireDepartureBeforeNextUnlock = false
            departureBelowThresholdSince = nil
            backoffResumeGraceUntil = nil
            isActivitySuppressed = false
            state = .unconfigured
            updateScanMode(.stopped, effects: &effects)
            return
        }

        if deviceChanged {
            abortIfUnlocking(&effects)
            rssiFilter.reset()
            signalReferenceTime = now
            requireDepartureBeforeNextUnlock = false
            departureBelowThresholdSince = nil
            backoffResumeGraceUntil = nil
            if case .paused = state {
                // Keep paused if user explicitly paused; new device takes effect on resume.
            } else if sessionState != .unlocked {
                lockedOrigin = .manual
                manualLockAwaitingDeparture = config.manualLockGuardEnabled
                state = .lockedManually
            } else {
                manualLockAwaitingDeparture = false
                state = .scanning
            }
            if isBluetoothReadyForMonitoring {
                updateScanMode(.reconnect, effects: &effects)
            } else {
                updateScanMode(.stopped, effects: &effects)
            }
        }
    }

    private mutating func handleUpdateSelectedDeviceName(id: UUID, name: String) {
        guard config.selectedDeviceID == id else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        config.selectedDeviceName = trimmed
    }

    private mutating func handleMarkDeviceBonded(id: UUID) {
        guard config.selectedDeviceID == id else { return }
        config.setBondedDeviceID(id)
    }

    private mutating func handleClearDeviceBond(id: UUID) {
        guard config.selectedDeviceID == id else { return }
        config.setBondedDeviceID(nil)
    }

    private mutating func handleUpdateConfig(_ newConfig: ProxLockConfig, at now: Date, effects: inout [ProxLockEffect]) {
        let previousDeviceID = config.selectedDeviceID
        var sanitized = newConfig
        if sanitized.selectedDeviceID == nil || sanitized.bondedDeviceID != sanitized.selectedDeviceID {
            sanitized.setBondedDeviceID(nil)
        }
        config = sanitized
        rssiFilter.updateAlpha(sanitized.emaAlpha)

        if !newConfig.manualLockGuardEnabled {
            manualLockAwaitingDeparture = false
        }

        if previousDeviceID != newConfig.selectedDeviceID {
            handleConfigureDevice(
                id: newConfig.selectedDeviceID,
                name: newConfig.selectedDeviceName,
                at: now,
                effects: &effects
            )
        } else {
            reconcileScanMode(userIdleSeconds: nil, at: now, effects: &effects)
        }
    }

    private mutating func handlePause(until: Date?, effects: inout [ProxLockEffect]) {
        guard config.selectedDeviceID != nil else {
            state = .unconfigured
            updateScanMode(.stopped, effects: &effects)
            return
        }

        abortIfUnlocking(&effects)
        isActivitySuppressed = false
        departureBelowThresholdSince = nil
        backoffResumeGraceUntil = nil
        state = .paused(until: until)
        updateScanMode(.stopped, effects: &effects)
    }

    private mutating func handleResume(at now: Date, sessionState newSessionState: ScreenSessionState, effects: inout [ProxLockEffect]) {
        sessionState = newSessionState
        guard config.selectedDeviceID != nil else {
            state = .unconfigured
            updateScanMode(.stopped, effects: &effects)
            return
        }

        rssiFilter.reset()
        signalReferenceTime = now
        isActivitySuppressed = false
        requireDepartureBeforeNextUnlock = false
        departureBelowThresholdSince = nil
        lockRetrySuppressedUntil = nil

        if newSessionState != .unlocked {
            lockedOrigin = .manual
            manualLockAwaitingDeparture = config.manualLockGuardEnabled
            state = .lockedManually
        } else {
            manualLockAwaitingDeparture = false
            state = .scanning
        }

        if isBluetoothReadyForMonitoring {
            updateScanMode(.reconnect, effects: &effects)
        } else {
            updateScanMode(.stopped, effects: &effects)
        }
    }

    private mutating func handleRssiSample(rssi: Int, at now: Date, effects: inout [ProxLockEffect]) {
        guard config.selectedDeviceID != nil else { return }
        guard !isSystemSleeping, bluetoothState == .poweredOn else { return }
        if case .paused = state { return }

        guard rssiFilter.ingest(rawRssi: rssi, at: now), let smoothed = rssiFilter.smoothedRssi else {
            return
        }

        let (lockThreshold, unlockThreshold) = limits(at: now)

        switch state {
        case .unconfigured, .paused:
            break

        case .scanning:
            if sessionState == .unlocked && smoothed >= lockThreshold {
                lockRetrySuppressedUntil = nil
                backoffResumeGraceUntil = nil
                state = .presentUnlocked
            }

        case .presentUnlocked:
            if smoothed >= lockThreshold {
                lockRetrySuppressedUntil = nil
                backoffResumeGraceUntil = nil
            }

        case .awayGrace:
            if smoothed >= lockThreshold {
                backoffResumeGraceUntil = nil
                state = .presentUnlocked
            }

        case .lockedByProxLock, .lockedManually:
            if smoothed < lockThreshold {
                observeLowRssiForDeparture(at: now)
            } else {
                departureBelowThresholdSince = nil
                if smoothed >= unlockThreshold {
                    tryStartUnlock(at: now, effects: &effects)
                }
            }

        case .unlocking:
            break

        case .unlockCooldown:
            if smoothed < lockThreshold {
                observeLowRssiForDeparture(at: now)
            } else {
                departureBelowThresholdSince = nil
            }
        }
    }

    private mutating func handleTick(
        at now: Date,
        userIdleSeconds: TimeInterval,
        sessionState newSessionState: ScreenSessionState,
        effects: inout [ProxLockEffect]
    ) {
        let previousSessionState = sessionState
        sessionState = newSessionState
        _ = limits(at: now) // notices the clock changing the limits, even without a signal

        // Reconcile confirmed lock/unlock transitions; offConsole/unknown NEVER counts as an
        // unlock and NEVER clears consecutiveUnconfirmedUnlockAttempts. Returning from
        // offConsole/unknown resets the signal-loss window so unmonitored time cannot disarm
        // Manual-Lock Guard.
        let wasUnmonitoredSession = (previousSessionState == .offConsole || previousSessionState == .unknown)
        switch newSessionState {
        case .locked:
            if wasUnmonitoredSession {
                rssiFilter.reset()
                departureBelowThresholdSince = nil
                signalReferenceTime = now
            } else if previousSessionState == .unlocked {
                handleScreenLocked(at: now, effects: &effects)
            }
        case .unlocked:
            if wasUnmonitoredSession {
                rssiFilter.reset()
                departureBelowThresholdSince = nil
                signalReferenceTime = now
            }
            if previousSessionState != .unlocked {
                handleScreenUnlocked(at: now, effects: &effects)
            }
        case .offConsole, .unknown:
            if case .unlocking = state {
                abortIfUnlocking(&effects)
                state = (lockedOrigin == .manual) ? .lockedManually : .lockedByProxLock
            }
            if case .awayGrace = state {
                state = .scanning
            }
            rssiFilter.reset()
            departureBelowThresholdSince = nil
            // `.screenLocked` can arrive before the next tick, so restart the window here as well.
            signalReferenceTime = now
            isActivitySuppressed = false
            isThresholdDragActive = false
            updateScanMode(.stopped, effects: &effects)
            return
        }

        // Auto-resume timed pauses once expiry arrives.
        if case let .paused(until) = state {
            if let expiry = until, now >= expiry {
                handleResume(at: now, sessionState: newSessionState, effects: &effects)
            } else {
                updateScanMode(.stopped, effects: &effects)
                return
            }
        }

        guard config.selectedDeviceID != nil else {
            state = .unconfigured
            updateScanMode(.stopped, effects: &effects)
            return
        }

        if isSystemSleeping || bluetoothState != .poweredOn {
            isActivitySuppressed = false
            updateScanMode(.stopped, effects: &effects)
            return
        }

        switch state {
        case let .unlocking(attemptAt):
            if newSessionState == .unlocked {
                handleScreenUnlocked(at: now, effects: &effects)
            } else if now.timeIntervalSince(attemptAt) >= config.unlockAttemptTimeoutSeconds {
                activeUnlockAttemptID = nil
                effects.append(.abortUnlock)
                recordUnconfirmedUnlockAndEnterCooldown(at: now)
            }

        case let .unlockCooldown(until):
            if newSessionState == .unlocked {
                handleScreenUnlocked(at: now, effects: &effects)
            } else {
                checkSignalLossDepartureOnTick(at: now)
                if now >= until {
                    state = (lockedOrigin == .manual) ? .lockedManually : .lockedByProxLock
                    if let smoothed = rssiFilter.smoothedRssi,
                       smoothed >= limits(at: now).unlock {
                        tryStartUnlock(at: now, effects: &effects)
                    }
                }
            }

        case .lockedByProxLock:
            if newSessionState == .unlocked {
                if let pendingUntil = pendingProxLockAttributionUntil, now <= pendingUntil {
                    // Lock command is still engaging; wait for macOS lock confirmation.
                } else {
                    pendingProxLockAttributionUntil = nil
                    lockRetrySuppressedUntil = now.addingTimeInterval(Self.lockFailureRetryBackoffSeconds)
                    handleScreenUnlocked(at: now, effects: &effects)
                }
            } else {
                pendingProxLockAttributionUntil = nil
                checkSignalLossDepartureOnTick(at: now)
            }

        case .lockedManually:
            if newSessionState == .unlocked {
                handleScreenUnlocked(at: now, effects: &effects)
            } else {
                checkSignalLossDepartureOnTick(at: now)
            }

        case .scanning, .presentUnlocked, .awayGrace:
            if newSessionState == .locked {
                handleScreenLocked(at: now, effects: &effects)
            } else {
                evaluateUnlockedProximity(at: now, userIdleSeconds: userIdleSeconds, effects: &effects)
            }

        case .unconfigured, .paused:
            break
        }

        reconcileScanMode(userIdleSeconds: userIdleSeconds, at: now, effects: &effects)
    }

    private mutating func handleScreenLocked(at now: Date, effects: inout [ProxLockEffect]) {
        sessionState = .locked
        isActivitySuppressed = false
        isThresholdDragActive = false
        lockRetrySuppressedUntil = nil
        departureBelowThresholdSince = nil
        backoffResumeGraceUntil = nil

        guard config.selectedDeviceID != nil else { return }
        if case .paused = state { return }

        if case .unlocking = state { return }
        if case .unlockCooldown = state { return }
        if case .lockedByProxLock = state {
            pendingProxLockAttributionUntil = nil
            return
        }
        if case .lockedManually = state { return }

        let attributedToProxLock: Bool
        if let attributionUntil = pendingProxLockAttributionUntil, now <= attributionUntil {
            attributedToProxLock = true
        } else {
            attributedToProxLock = false
        }
        pendingProxLockAttributionUntil = nil

        if attributedToProxLock {
            lockedOrigin = .proxLock
            manualLockAwaitingDeparture = false
            state = .lockedByProxLock
        } else {
            lockedOrigin = .manual
            manualLockAwaitingDeparture = config.manualLockGuardEnabled
            state = .lockedManually
        }

        signalReferenceTime = now
        reconcileScanMode(userIdleSeconds: nil, at: now, effects: &effects)
    }

    private mutating func handleScreenUnlocked(at now: Date, effects: inout [ProxLockEffect]) {
        sessionState = .unlocked
        if let typedAt = passwordTypedAt {
            typedPasswordDidNotUnlock = now.timeIntervalSince(typedAt) >= Self.typedPasswordUnlockWindowSeconds
            passwordTypedAt = nil
        }
        pendingProxLockAttributionUntil = nil
        manualLockAwaitingDeparture = false
        requireDepartureBeforeNextUnlock = false
        consecutiveUnconfirmedUnlockAttempts = 0
        departureBelowThresholdSince = nil

        guard config.selectedDeviceID != nil else {
            state = .unconfigured
            return
        }

        if case .paused = state {
            return
        }

        abortIfUnlocking(&effects)
        signalReferenceTime = now

        if let smoothed = rssiFilter.smoothedRssi, smoothed >= limits(at: now).lock {
            state = .presentUnlocked
        } else {
            state = .scanning
        }
        reconcileScanMode(userIdleSeconds: nil, at: now, effects: &effects)
    }

    private mutating func handleUnlockCompleted(
        attemptID: UUID,
        success: Bool,
        at now: Date,
        effects: inout [ProxLockEffect]
    ) {
        guard case .unlocking = state, activeUnlockAttemptID == attemptID else {
            return
        }
        activeUnlockAttemptID = nil
        if success {
            passwordTypedAt = now
        }

        if sessionState == .unlocked {
            handleScreenUnlocked(at: now, effects: &effects)
            return
        }

        recordUnconfirmedUnlockAndEnterCooldown(at: now)
        reconcileScanMode(userIdleSeconds: nil, at: now, effects: &effects)
    }

    private mutating func handleLockFailed(at now: Date, effects: inout [ProxLockEffect]) {
        guard case .lockedByProxLock = state, sessionState == .unlocked else { return }
        pendingProxLockAttributionUntil = nil
        lockRetrySuppressedUntil = now.addingTimeInterval(Self.lockFailureRetryBackoffSeconds)
        state = .scanning
        reconcileScanMode(userIdleSeconds: nil, at: now, effects: &effects)
    }

    private mutating func handlePasswordUpdated(at now: Date, effects: inout [ProxLockEffect]) {
        passwordTypedAt = nil
        typedPasswordDidNotUnlock = false
        consecutiveUnconfirmedUnlockAttempts = 0
        requireDepartureBeforeNextUnlock = false
        if case .unlockCooldown = state {
            state = (lockedOrigin == .manual) ? .lockedManually : .lockedByProxLock
        }
        if sessionState == .locked,
           let smoothed = rssiFilter.smoothedRssi,
           smoothed >= limits(at: now).unlock {
            tryStartUnlock(at: now, effects: &effects)
        }
    }

    private mutating func handleBluetoothStateChanged(
        _ newState: BluetoothPowerState,
        at now: Date,
        effects: inout [ProxLockEffect]
    ) {
        let previous = bluetoothState
        bluetoothState = newState

        if newState != .poweredOn {
            interruptUnlock(at: now, effects: &effects)
            rssiFilter.reset()
            departureBelowThresholdSince = nil
            backoffResumeGraceUntil = nil
            isActivitySuppressed = false
            if case .awayGrace = state {
                state = .scanning
            }
            updateScanMode(.stopped, effects: &effects)
            return
        }

        if previous != .poweredOn {
            rssiFilter.reset()
            departureBelowThresholdSince = nil
            signalReferenceTime = now
            if isMonitoringActive {
                updateScanMode(.reconnect, effects: &effects)
            }
        }
    }

    private mutating func handleSystemWillSleep(at now: Date, effects: inout [ProxLockEffect]) {
        isSystemSleeping = true
        interruptUnlock(at: now, effects: &effects)
        rssiFilter.reset()
        departureBelowThresholdSince = nil
        backoffResumeGraceUntil = nil
        isActivitySuppressed = false
        isThresholdDragActive = false
        if case .awayGrace = state {
            state = .scanning
        }
        updateScanMode(.stopped, effects: &effects)
    }

    private mutating func handleSystemDidWake(
        at now: Date,
        sessionState newSessionState: ScreenSessionState,
        effects: inout [ProxLockEffect]
    ) {
        isSystemSleeping = false
        sessionState = newSessionState
        rssiFilter.reset()
        departureBelowThresholdSince = nil
        signalReferenceTime = now
        isActivitySuppressed = false

        guard config.selectedDeviceID != nil else {
            state = .unconfigured
            updateScanMode(.stopped, effects: &effects)
            return
        }

        if case .paused = state {
            updateScanMode(.stopped, effects: &effects)
            return
        }

        switch newSessionState {
        case .locked, .offConsole, .unknown:
            switch state {
            case .lockedByProxLock, .lockedManually, .unlockCooldown:
                break
            default:
                lockedOrigin = .manual
                manualLockAwaitingDeparture = config.manualLockGuardEnabled
                state = .lockedManually
            }
        case .unlocked:
            passwordTypedAt = nil
            manualLockAwaitingDeparture = false
            requireDepartureBeforeNextUnlock = false
            consecutiveUnconfirmedUnlockAttempts = 0
            state = .scanning
        }

        if bluetoothState == .poweredOn && newSessionState != .offConsole && newSessionState != .unknown {
            updateScanMode(.reconnect, effects: &effects)
        } else {
            updateScanMode(.stopped, effects: &effects)
        }
    }

    // MARK: - Helpers

    /// The limits that apply now.
    ///
    /// The clock alone must never unlock a locked Mac, nor count as the iPhone leaving. Otherwise an
    /// iPhone lying in the next room could suddenly be close enough, or end the wait after locking by
    /// hand. So the higher unlock limit and the lower lock limit stay until the Mac is unlocked or the
    /// iPhone has been away.
    private mutating func limits(at now: Date) -> (lock: Double, unlock: Double) {
        let active = config.activeThresholds(at: now, calendar: calendar)
        if sessionState == .unlocked {
            heldLimits = nil
        } else if let last = lastActiveThresholds, last.isScheduledWindow != active.isScheduledWindow {
            let held = heldLimits ?? (last.lock, last.unlock)
            heldLimits = (min(held.lock, last.lock), max(held.unlock, last.unlock))
        }
        lastActiveThresholds = active
        guard let held = heldLimits else { return (Double(active.lock), Double(active.unlock)) }
        return (Double(min(active.lock, held.lock)), Double(max(active.unlock, held.unlock)))
    }

    private var isBluetoothReadyForMonitoring: Bool {
        !isSystemSleeping && bluetoothState == .poweredOn && sessionState != .offConsole && sessionState != .unknown
    }

    private var isMonitoringActive: Bool {
        guard config.selectedDeviceID != nil else { return false }
        if case .paused = state { return false }
        return isBluetoothReadyForMonitoring
    }

    private mutating func recordUnconfirmedUnlockAndEnterCooldown(at now: Date) {
        consecutiveUnconfirmedUnlockAttempts += 1
        requireDepartureBeforeNextUnlock = true
        departureBelowThresholdSince = nil
        state = .unlockCooldown(until: now.addingTimeInterval(config.unlockCooldownSeconds))
    }

    /// Requires a FRESH below-threshold RSSI sample at or after `departureConfirmationSeconds`
    /// to confirm sustained weak-RSSI departure. Silence alone can ONLY clear departure once the
    /// full `signalLossTimeoutSeconds` expires.
    private mutating func observeLowRssiForDeparture(at now: Date) {
        if config.departureConfirmationSeconds <= 0 {
            manualLockAwaitingDeparture = false
            requireDepartureBeforeNextUnlock = false
            departureBelowThresholdSince = nil
            heldLimits = nil
            return
        }

        if let since = departureBelowThresholdSince {
            if now.timeIntervalSince(since) >= config.departureConfirmationSeconds {
                manualLockAwaitingDeparture = false
                requireDepartureBeforeNextUnlock = false
                heldLimits = nil
            }
        } else {
            departureBelowThresholdSince = now
        }
    }

    private mutating func checkSignalLossDepartureOnTick(at now: Date) {
        if rssiFilter.isSignalLost(
            at: now,
            timeout: config.signalLossTimeoutSeconds,
            referenceTime: signalReferenceTime
        ) {
            // Signal is genuinely lost: invalidate stale cached RSSI so a brand new qualifying
            // sample on return is strictly required before unlocking.
            rssiFilter.reset()
            signalReferenceTime = now
            departureBelowThresholdSince = nil
            manualLockAwaitingDeparture = false
            requireDepartureBeforeNextUnlock = false
            heldLimits = nil
        }
    }

    private mutating func evaluateUnlockedProximity(
        at now: Date,
        userIdleSeconds: TimeInterval,
        effects: inout [ProxLockEffect]
    ) {
        let suppressedByActivity = config.activityGuardEnabled && userIdleSeconds < config.activityGuardWindowSeconds
        isActivitySuppressed = suppressedByActivity

        if suppressedByActivity {
            if case .awayGrace = state {
                state = .presentUnlocked
            }
            return
        }

        if scanMode == .lowPowerBackoff {
            resumeFromLowPowerBackoff(at: now, effects: &effects)
            return
        }

        let lockThreshold = limits(at: now).lock
        let inBackoffResumeGrace = backoffResumeGraceUntil.map { now < $0 } ?? false
        let isSignalLost = !inBackoffResumeGrace && rssiFilter.isSignalLost(
            at: now,
            timeout: config.signalLossTimeoutSeconds,
            referenceTime: signalReferenceTime
        )
        let isBelowLockThreshold: Bool
        if let smoothed = rssiFilter.smoothedRssi {
            isBelowLockThreshold = smoothed < lockThreshold
        } else {
            isBelowLockThreshold = false
        }
        let isAway = isBelowLockThreshold || isSignalLost

        switch state {
        case .scanning, .presentUnlocked:
            if isAway {
                if let suppressedUntil = lockRetrySuppressedUntil, now < suppressedUntil {
                    return
                }
                state = .awayGrace(since: now)
            } else if let smoothed = rssiFilter.smoothedRssi, smoothed >= lockThreshold {
                lockRetrySuppressedUntil = nil
                state = .presentUnlocked
            }

        case let .awayGrace(since):
            if !isAway {
                state = .presentUnlocked
            } else if !isThresholdDragActive, now.timeIntervalSince(since) >= config.lockDelaySeconds {
                lockedOrigin = .proxLock
                manualLockAwaitingDeparture = false
                requireDepartureBeforeNextUnlock = false
                departureBelowThresholdSince = nil
                pendingProxLockAttributionUntil = now.addingTimeInterval(
                    config.walkAwayAction == .screensaver
                        ? Self.screenSaverLockAttributionWindowSeconds
                        : Self.lockAttributionWindowSeconds
                )
                state = .lockedByProxLock
                effects.append(.lockScreen(config.walkAwayAction))
            }

        default:
            break
        }
    }

    private mutating func tryStartUnlock(at now: Date, effects: inout [ProxLockEffect]) {
        guard sessionState == .locked else { return }
        guard isMonitoringActive else { return }
        guard !requireDepartureBeforeNextUnlock else { return }
        guard !isAutoUnlockLockedOut else { return }

        switch state {
        case .lockedByProxLock:
            let attemptID = UUID()
            activeUnlockAttemptID = attemptID
            state = .unlocking(attemptAt: now)
            effects.append(.attemptUnlock(attemptID: attemptID))

        case .lockedManually:
            if config.manualLockGuardEnabled && manualLockAwaitingDeparture {
                return
            }
            let attemptID = UUID()
            activeUnlockAttemptID = attemptID
            state = .unlocking(attemptAt: now)
            effects.append(.attemptUnlock(attemptID: attemptID))

        default:
            break
        }
    }

    private mutating func abortIfUnlocking(_ effects: inout [ProxLockEffect]) {
        if case .unlocking = state {
            activeUnlockAttemptID = nil
            effects.append(.abortUnlock)
        }
    }

    /// Bluetooth dropping or the Mac sleeping mid-attempt says nothing about the password, so it is
    /// not counted as a failed attempt. The cooldown still limits how soon ProxLock types again.
    private mutating func interruptUnlock(at now: Date, effects: inout [ProxLockEffect]) {
        guard case .unlocking = state else { return }
        abortIfUnlocking(&effects)
        state = .unlockCooldown(until: now.addingTimeInterval(config.unlockCooldownSeconds))
    }

    private mutating func reconcileScanMode(
        userIdleSeconds: TimeInterval?,
        at now: Date,
        effects: inout [ProxLockEffect]
    ) {
        guard isMonitoringActive else {
            updateScanMode(.stopped, effects: &effects)
            return
        }

        if state == .presentUnlocked,
           config.activityGuardEnabled,
           let idle = userIdleSeconds {
            let backoffCutoff = max(1.0, config.activityGuardWindowSeconds - 2.0)
            if idle < backoffCutoff {
                updateScanMode(.lowPowerBackoff, effects: &effects)
                return
            }
        }

        if scanMode == .lowPowerBackoff {
            resumeFromLowPowerBackoff(at: now, effects: &effects)
            return
        }
        updateScanMode(.active, effects: &effects)
    }

    private mutating func resumeFromLowPowerBackoff(at now: Date, effects: inout [ProxLockEffect]) {
        let hasFreshActiveSample: Bool
        if let lastSampleAt = rssiFilter.lastValidSampleAt {
            let age = now.timeIntervalSince(lastSampleAt)
            hasFreshActiveSample = age >= 0 && age < Self.backoffFreshSampleWindowSeconds
        } else {
            hasFreshActiveSample = false
        }

        if !hasFreshActiveSample {
            rssiFilter.reset()
            signalReferenceTime = now
            backoffResumeGraceUntil = now.addingTimeInterval(Self.backoffResumeGraceSeconds)
        } else {
            signalReferenceTime = now
            backoffResumeGraceUntil = nil
        }
        updateScanMode(.active, effects: &effects)
    }

    private mutating func updateScanMode(_ newMode: ScanMode, effects: inout [ProxLockEffect]) {
        if scanMode != newMode || newMode == .reconnect {
            scanMode = newMode
            effects.append(.setScanMode(newMode))
        }
    }
}
