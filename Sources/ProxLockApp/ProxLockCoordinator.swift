import AppKit
import Foundation
import IOBluetooth
import ProxLockCore
import ProxLockUI

@MainActor
final class ProxLockCoordinator: ProxLockPopoverCoordinating {
    private let settingsStore: SettingsStore
    private let signalLearning = SignalLearning()
    private let keychainStore: KeychainPasswordStore
    private let screenInspector: SystemScreenStateInspector
    private let lockController: ScreenLockController
    private let unlockController: ScreenUnlockController
    private var bleMonitor: BleProximityMonitor!
    private var updater: ProxLockUpdater!

    private var engine: ProxLockEngine
    private var tickTimer: Timer?
    private var distributedObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    private(set) var discoveredDevices: [DiscoveredBleDevice] = []
    private(set) var lastStatusWarning: ProxLockWarning?
    private(set) var hasSavedPassword: Bool = false
    private(set) var pairingState: TargetPairingState = .unconfigured
    private var targetSelectionGeneration: UInt64 = 0
    private var isPopoverOpen = false

    var onSnapshotUpdated: ((ProxLockSnapshot) -> Void)?
    var onDiscoveredDevicesUpdated: (([DiscoveredBleDevice]) -> Void)?
    var onUpdateStateChanged: ((ProxLockUpdateState) -> Void)?
    var onPairingStateChanged: ((TargetPairingState) -> Void)?

    init() {
        self.settingsStore = SettingsStore()
        self.keychainStore = KeychainPasswordStore()
        self.screenInspector = SystemScreenStateInspector()
        self.lockController = ScreenLockController(screenInspector: screenInspector)
        self.unlockController = ScreenUnlockController(
            keychainStore: keychainStore,
            screenInspector: screenInspector
        )

        let config = settingsStore.loadConfig()
        let initialSessionState = screenInspector.currentSessionState()
        self.engine = ProxLockEngine(
            config: config,
            initialSessionState: initialSessionState,
            initialBluetoothState: .unknown,
            now: Date()
        )
        self.pairingState = Self.initialPairingState(for: config)

        self.bleMonitor = BleProximityMonitor(
            onBluetoothStateChanged: { [weak self] btState in
                Task { @MainActor [weak self] in
                    self?.dispatch(.bluetoothStateChanged(btState, at: Date()))
                }
            },
            onTargetRssiSample: { [weak self] rssi, at in
                Task { @MainActor [weak self] in
                    self?.dispatch(.rssiSample(rssi: rssi, at: at))
                }
            },
            onDiscoveredDevicesChanged: { [weak self] devices in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.discoveredDevices = devices
                    self.onDiscoveredDevicesUpdated?(devices)
                }
            },
            onTargetNameResolved: { [weak self] id, friendlyName in
                Task { @MainActor [weak self] in
                    guard let self, self.engine.config.selectedDeviceID == id else { return }
                    let currentName = self.engine.config.selectedDeviceName ?? ""
                    let isGenericOrFallback = currentName.isEmpty
                        || AppleDeviceModels.isGenericDeviceName(currentName)
                        || currentName.hasPrefix("Apple ")
                        || currentName.hasPrefix("BLE Device ")
                    if isGenericOrFallback && currentName != friendlyName {
                        self.dispatch(.updateSelectedDeviceName(id: id, name: friendlyName))
                        self.settingsStore.saveConfig(self.engine.config)
                    }
                }
            },
            onTargetBondVerified: { [weak self] id, generation in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self,
                              self.engine.config.selectedDeviceID == id,
                              self.targetSelectionGeneration == generation else {
                            return
                        }
                        self.dispatch(.markDeviceBonded(id: id))
                        self.settingsStore.saveConfig(self.engine.config)
                        self.bleMonitor.setTargetDeviceID(
                            self.engine.config.selectedDeviceID,
                            bondedID: self.engine.config.bondedDeviceID,
                            generation: self.targetSelectionGeneration,
                            osPairedDeviceNames: Self.snapshotPairedBluetoothDeviceNames()
                        )
                        self.pairingState = .paired
                        self.onPairingStateChanged?(.paired)
                    }
                }
            },
            onTargetBondLost: { [weak self] id, generation in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self,
                              self.engine.config.selectedDeviceID == id,
                              self.targetSelectionGeneration == generation else {
                            return
                        }
                        self.dispatch(.clearDeviceBond(id: id))
                        self.settingsStore.saveConfig(self.engine.config)
                        self.pairingState = .unpaired
                        self.onPairingStateChanged?(.unpaired)
                    }
                }
            },
            onPairingStateChanged: { [weak self] id, generation, newState in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self,
                              self.engine.config.selectedDeviceID == id,
                              self.targetSelectionGeneration == generation else {
                            return
                        }
                        self.pairingState = newState
                        self.onPairingStateChanged?(newState)
                    }
                }
            }
        )

        self.updater = ProxLockUpdater(
            canRestart: { [weak self] in self?.canRestartForUpdate ?? false },
            onPrepareTerminate: { [weak self] in self?.prepareForUpdateTermination() }
        )
        self.updater.installsAutomatically = settingsStore.isAutoUpdateEnabled
        self.updater.onStateChanged = { [weak self] state in
            self?.onUpdateStateChanged?(state)
        }
    }

    var snapshot: ProxLockSnapshot {
        engine.snapshot
    }

    var updateState: ProxLockUpdateState {
        updater.state
    }

    var learnedSignal: LearnedSignal {
        signalLearning.learned
    }

    var dismissedSuggestion: RangeSuggestion? {
        signalLearning.dismissed
    }

    var isAccessibilityTrusted: Bool {
        screenInspector.isAccessibilityTrusted()
    }

    var isLaunchAtLoginEnabled: Bool {
        settingsStore.isLaunchAtLoginEnabled
    }

    var isAutoUpdateEnabled: Bool {
        settingsStore.isAutoUpdateEnabled
    }

    /// Never restart under an open popover or dialog, where someone may be typing a password.
    private var canRestartForUpdate: Bool {
        !isPopoverOpen && NSApp.modalWindow == nil && ProxLockUpdateSchedule.canRestart(
            snapshot: engine.snapshot,
            sessionState: screenInspector.currentSessionState(),
            userIdleSeconds: screenInspector.userIdleSeconds(),
            at: Date()
        )
    }

    func start() {
        refreshPasswordStatusCache()
        registerSystemObservers()
        bleMonitor.setTargetDeviceID(
            engine.config.selectedDeviceID,
            bondedID: engine.config.bondedDeviceID,
            generation: targetSelectionGeneration,
            osPairedDeviceNames: Self.snapshotPairedBluetoothDeviceNames()
        )
        bleMonitor.start()
        startTickTimer()
        onSnapshotUpdated?(engine.snapshot)
    }

    func stop() {
        updater.stop()
        prepareForUpdateTermination()
    }

    private func prepareForUpdateTermination() {
        tickTimer?.invalidate()
        tickTimer = nil
        signalLearning.save()
        unlockController.abortCurrentAttempt()
        bleMonitor.stop()

        let distCenter = DistributedNotificationCenter.default()
        for observer in distributedObservers {
            distCenter.removeObserver(observer)
        }
        distributedObservers.removeAll()

        let wsCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            wsCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    // MARK: - User Actions from Menu Bar UI

    func setPopoverOpen(_ open: Bool) {
        isPopoverOpen = open
        bleMonitor.setPopoverOpen(open)
        if open {
            refreshPasswordStatusCache()
            onSnapshotUpdated?(engine.snapshot)
        } else {
            lastStatusWarning = nil // it has been seen now
        }
    }

    /// Scans for nearby devices, which is only worth it while the iPhone picker is on screen.
    func setPickerVisible(_ visible: Bool) {
        bleMonitor.setPickerActive(visible)
    }

    func refreshDeviceScan() {
        bleMonitor.triggerManualRefresh(osPairedDeviceNames: Self.snapshotPairedBluetoothDeviceNames())
    }

    func selectDevice(id: UUID?, name: String?) {
        targetSelectionGeneration &+= 1
        signalLearning.phoneWillChange(from: engine.config.selectedDeviceID, to: id)
        dispatch(.configureDevice(id: id, name: name, at: Date()))
        settingsStore.saveConfig(engine.config)
        bleMonitor.setTargetDeviceID(
            engine.config.selectedDeviceID,
            bondedID: engine.config.bondedDeviceID,
            generation: targetSelectionGeneration,
            osPairedDeviceNames: Self.snapshotPairedBluetoothDeviceNames()
        )
        let nextPairing = Self.initialPairingState(for: engine.config)
        pairingState = nextPairing
        onPairingStateChanged?(nextPairing)
    }

    func updateConfig(_ transform: (inout ProxLockConfig) -> Void) {
        var updated = engine.config
        transform(&updated)
        settingsStore.saveConfig(updated)
        dispatch(.updateConfig(updated, at: Date()))
    }

    func setThresholdDragActive(_ active: Bool) {
        dispatch(.thresholdDragChanged(isActive: active))
    }

    func dismissSuggestion(_ suggestion: RangeSuggestion) {
        signalLearning.dismiss(suggestion)
    }

    func resetLearnedSignal() {
        signalLearning.reset()
    }

    func setPauseMode(until: Date?, active: Bool) {
        if active {
            dispatch(.resume(at: Date(), sessionState: screenInspector.currentSessionState()))
        } else {
            dispatch(.pause(until: until, at: Date()))
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) throws {
        try settingsStore.setLaunchAtLogin(enabled)
        onSnapshotUpdated?(engine.snapshot)
    }

    func setAutoUpdate(_ enabled: Bool) {
        settingsStore.setAutoUpdate(enabled)
        updater.installsAutomatically = enabled
    }

    func saveLoginPassword(utf8Bytes: inout [UInt8]) throws {
        do {
            try keychainStore.savePasswordBytes(&utf8Bytes)
        } catch {
            refreshPasswordStatusCache() // the previous password may already be gone
            throw error
        }
        hasSavedPassword = true
        lastStatusWarning = nil
        dispatch(.passwordUpdated(at: Date()))
    }

    func clearLoginPassword() throws {
        try keychainStore.deletePassword()
        hasSavedPassword = false
        lastStatusWarning = nil
        onSnapshotUpdated?(engine.snapshot)
    }

    func openBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }

    func openBluetoothPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
            NSWorkspace.shared.open(url)
        }
    }

    func openAccessibilitySettings() {
        screenInspector.promptAccessibilityTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openLockScreenSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func handleUpdateAction() {
        updater.handleUserAction()
    }

    func describeError(_ error: Error) -> String {
        if let kcError = error as? KeychainPasswordError {
            return kcError.userFacingMessage
        }
        return error.localizedDescription
    }

    // MARK: - Internal Engine Dispatch & Effects

    private func refreshPasswordStatusCache() {
        hasSavedPassword = keychainStore.hasPassword()
    }

    private func dispatch(_ event: ProxLockEvent) {
        for effect in engine.handle(event) {
            execute(effect)
        }
        onSnapshotUpdated?(engine.snapshot)
    }

    private func execute(_ effect: ProxLockEffect) {
        switch effect {
        case let .lockScreen(action):
            lockController.lock(action: action) { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch result {
                    case .locked, .screensaverDismissed:
                        break
                    case let .failed(reason):
                        self.lastStatusWarning = ProxLockWarning(reason, remedy: .openLockScreenSettings)
                        self.dispatch(.lockFailed(at: Date()))
                    }
                }
            }

        case let .attemptUnlock(attemptID):
            lastStatusWarning = nil
            unlockController.attemptUnlock { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let isCurrentAttempt = (self.engine.activeAttemptID == attemptID)
                    switch result {
                    case .success:
                        self.dispatch(.unlockCompleted(attemptID: attemptID, success: true, at: Date()))
                    case let .failure(error):
                        if isCurrentAttempt, error != .cancelled, error != .screenNotLocked {
                            self.lastStatusWarning = Self.describeUnlockError(error)
                        }
                        self.dispatch(.unlockCompleted(attemptID: attemptID, success: false, at: Date()))
                    }
                }
            }

        case .abortUnlock:
            unlockController.abortCurrentAttempt()

        case let .setScanMode(mode):
            bleMonitor.setScanMode(mode)
        }
    }

    private func startTickTimer() {
        tickTimer?.invalidate()
        // Register in `.common` run-loop modes (not only `.default`) so modal dialogs or open
        // menus can NEVER suspend walk-away locking or unlock timeout ticks.
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = Date()
                let idle = self.screenInspector.userIdleSeconds()
                let sessionState = self.screenInspector.currentSessionState()
                self.signalLearning.observe(
                    self.engine.snapshot,
                    sessionState: sessionState,
                    isDisplayAsleep: self.screenInspector.isMainDisplayAsleep(),
                    userIdleSeconds: idle,
                    at: now
                )
                self.dispatch(.tick(at: now, userIdleSeconds: idle, sessionState: sessionState))
                self.updater.tick(at: now)
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func registerSystemObservers() {
        let distCenter = DistributedNotificationCenter.default()

        let lockedObs = distCenter.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dispatch(.screenLocked(at: Date()))
            }
        }

        let unlockedObs = distCenter.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dispatch(.screenUnlocked(at: Date()))
            }
        }
        distributedObservers = [lockedObs, unlockedObs]

        let wsCenter = NSWorkspace.shared.notificationCenter

        let sleepObs = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.signalLearning.save()
                self?.dispatch(.systemWillSleep(at: Date()))
            }
        }

        let wakeObs = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.dispatch(.systemDidWake(at: Date(), sessionState: self.screenInspector.currentSessionState()))
            }
        }
        workspaceObservers = [sleepObs, wakeObs]
    }

    private static func snapshotPairedBluetoothDeviceNames() -> Set<String> {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return []
        }
        var names = Set<String>()
        for device in paired where device.isPaired() {
            if let raw = device.name?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty,
               !AppleDeviceModels.isGenericDeviceName(raw) {
                names.insert(raw.lowercased())
            }
        }
        return names
    }

    private static func initialPairingState(for config: ProxLockConfig) -> TargetPairingState {
        guard config.selectedDeviceID != nil else {
            return .unconfigured
        }
        return config.isSelectedDeviceBonded ? .paired : .unpaired
    }

    private static func describeUnlockError(_ error: ScreenUnlockError) -> ProxLockWarning {
        switch error {
        case .alreadyInFlight:
            return ProxLockWarning("Unlock already in progress.")
        case .accessibilityNotGranted:
            return ProxLockWarning(
                "ProxLock could not unlock your Mac, because Accessibility isn\u{2019}t allowed.",
                remedy: .allowAccessibility
            )
        case .screenNotLocked:
            return ProxLockWarning("Screen unlocked before password entry.")
        case .cancelled:
            return ProxLockWarning("Unlock aborted.")
        case let .keychainFailure(kcError):
            return ProxLockWarning(kcError.userFacingMessage, remedy: remedy(for: kcError))
        case .invalidPasswordEncoding:
            return ProxLockWarning("Saved password could not be decoded.", remedy: .updatePassword)
        case .eventSourceCreationFailed:
            return ProxLockWarning("Could not create keyboard event source.")
        }
    }

    /// Saving the password again helps unless the Keychain itself has to be unlocked or cleaned up first.
    private static func remedy(for error: KeychainPasswordError) -> ProxLockWarning.Remedy? {
        switch error {
        case .interactionNotAllowed, .unexpectedItemOwner, .ambiguousItems:
            return nil
        case .emptyPassword, .passwordTooLong, .itemNotFound, .accessControlCreationFailed, .unexpectedPayload, .osStatus:
            return .updatePassword
        }
    }
}
