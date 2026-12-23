import CoreBluetooth
import Foundation
import os
import ProxLockCore

/// CoreBluetooth proximity monitor running strictly on a dedicated serial dispatch queue.
///
/// Key reliability, identity, and efficiency properties:
/// - **True Active Mode:** Immediately connects to the configured target peripheral upon discovery
///   or startup reacquisition, stops passive scanning once `didReadRSSI` is streaming (eliminating
///   BLE radio contention), and polls local HCI `readRSSI()` every 2.0s continuously (including
///   during Activity Guard `.lowPowerBackoff`). Per-connection watchdog timestamps detect both
///   silent first connections and stalled reconnects cleanly without false cancellations.
/// - **Best-Effort Encrypted OS-Bond Verification:** On macOS 27 / iOS, CoreBluetooth strips ANCS/AMS
///   from third-party apps and iOS rejects Mac-initiated LE SMP pairing (`reason=8`), so permanent
///   iPhone identity comes from OS Bluetooth pairing (System Settings -> Bluetooth) or same Apple
///   Account Continuity. On target selection or explicit Refresh (and silently on wake only when
///   already bonded), ProxLock resolves unauthenticated `180A/2A24` Model Number + `IOBluetooth`
///   paired-device corroboration first, then runs a single read-only encrypted probe on Current Time
///   (`1805/2A2B`, with Battery `180F/2A19` fallback only when `IOBluetooth` corroborates pairing),
///   discarding all value bytes immediately. Mid-probe disconnects retain the attempt marker so
///   reconnect loops never spam authentication attempts.
/// - **Smart Picker Discovery:** Filters out distant/non-phone accessories (Find My, AirPods,
///   AirPlay, weak < -75 dBm beacons) from the bounded GATT `0x180A/0x2A24` probe queue, sorts
///   probes by RSSI descending so the desk iPhone resolves its friendly model name in < 0.5s, and
///   drops non-target advertisements in O(1) when the picker is closed.
final class BleProximityMonitor: NSObject, @unchecked Sendable {
    private static let targetRssiMinInterval: TimeInterval = 0.4
    private static let activeReadRssiIntervalSeconds: TimeInterval = 2.0
    private static let activeAdvertSuppressSeconds: TimeInterval = 2.5
    private static let activeStaleLinkFallbackSeconds: TimeInterval = 8.0
    private static let activeStaleLinkResetSeconds: TimeInterval = 16.0
    private static let connectingStallTimeoutSeconds: TimeInterval = 12.0
    private static let initialConnectBackoffSeconds: TimeInterval = 1.5
    private static let maxConnectBackoffSeconds: TimeInterval = 15.0
    private static let rapidDisconnectThresholdSeconds: TimeInterval = 5.0
    private static let bondCheckTimeoutSeconds: TimeInterval = 10.0
    private static let metadataDrainTimeoutSeconds: TimeInterval = 3.0
    private static let offlineBondCheckFallbackSeconds: TimeInterval = 12.0

    private static let pickerPublishMinInterval: TimeInterval = 1.0
    private static let pickerStaleSeconds: TimeInterval = 30.0
    private static let maxConcurrentProbes: Int = 3
    private static let maxProbeQueueSize: Int = 16
    private static let probeTimeoutSeconds: TimeInterval = 3.0
    private static let probeCooldownSeconds: TimeInterval = 60.0

    private static let knownAppleServiceStrings: [String] = [
        "D0611E78-BBB4-4591-A5F8-487910AE4366", // Apple Continuity
        "7905F431-B5CE-4E99-A40F-4B1E122D00D0", // ANCS
        "89D3502B-0F36-433A-8EF4-C502AD55F8DC", // AMS
        "1805", // Current Time
        "180F"  // Battery Service
    ]

    private struct ResolvedGattMetadata {
        var deviceName: String?
        var modelNumber: String?
        var lastProbedAt: Date
    }

    private struct ProbeQueueItem {
        let peripheral: CBPeripheral
        let prioritize: Bool
        let rssi: Int
    }

    private final class GattProbeSession {
        let peripheral: CBPeripheral
        let timeoutWorkItem: DispatchWorkItem
        let wasSystemConnected: Bool
        var initiatedConnection: Bool = false
        var hasRequestedServices: Bool = false
        var pendingServiceDiscoveries: Int = 0
        var pendingCharacteristicReads: Int = 0
        var servicesDiscovered: Bool = false

        init(peripheral: CBPeripheral, timeoutWorkItem: DispatchWorkItem, wasSystemConnected: Bool) {
            self.peripheral = peripheral
            self.timeoutWorkItem = timeoutWorkItem
            self.wasSystemConnected = wasSystemConnected
        }
    }

    private final class TargetBondCheckSession {
        enum StepState {
            case absent
            case discovering
            case ready(CBCharacteristic)
            case inFlight
            case exhausted
        }

        let targetID: UUID
        let generation: UInt64
        let hasIndependentOSMatch: Bool
        let timeoutWorkItem: DispatchWorkItem
        var modelNumberState: StepState = .absent
        var currentTimeState: StepState = .absent
        var batteryState: StepState = .absent
        var hasIssuedProtectedRead: Bool = false

        init(
            targetID: UUID,
            generation: UInt64,
            hasIndependentOSMatch: Bool,
            timeoutWorkItem: DispatchWorkItem
        ) {
            self.targetID = targetID
            self.generation = generation
            self.hasIndependentOSMatch = hasIndependentOSMatch
            self.timeoutWorkItem = timeoutWorkItem
        }
    }

    private let logger = Logger(subsystem: "com.jn04dev.proxlock", category: "BLE")
    private let genericAccessServiceUUID = CBUUID(string: "1800")
    private let deviceNameCharacteristicUUID = CBUUID(string: "2A00")
    private let deviceInfoServiceUUID = CBUUID(string: "180A")
    private let modelNumberCharacteristicUUID = CBUUID(string: "2A24")
    private let batteryServiceUUID = CBUUID(string: "180F")
    private let batteryLevelCharacteristicUUID = CBUUID(string: "2A19")
    private let currentTimeServiceUUID = CBUUID(string: "1805")
    private let currentTimeCharacteristicUUID = CBUUID(string: "2A2B")

    private let knownAppleServices: [CBUUID] = BleProximityMonitor.knownAppleServiceStrings.map { CBUUID(string: $0) }
    private lazy var probeServices: [CBUUID] = [deviceInfoServiceUUID, genericAccessServiceUUID]
    private lazy var bondVerificationServices: [CBUUID] = [currentTimeServiceUUID, batteryServiceUUID, deviceInfoServiceUUID]

    private let bleQueue = DispatchQueue(label: "com.jn04dev.proxlock.ble", qos: .utility)
    private var centralManager: CBCentralManager?

    // All mutable state below is strictly confined to `bleQueue`.
    private var targetDeviceID: UUID?
    private var bondedDeviceID: UUID?
    private var targetPeripheral: CBPeripheral?
    private var scanMode: ScanMode = .stopped
    private var isPickerActive: Bool = false
    private var isPopoverOpen: Bool = false
    private var isScanning: Bool = false
    private var isTargetActiveMode: Bool = false
    private var lastTargetRssiDeliveredAt: Date = .distantPast
    private var currentConnectionEstablishedAt: Date?
    private var lastRssiForCurrentConnectionAt: Date?
    private var lastPickerPublishedAt: Date = .distantPast
    private var connectedPollTimer: DispatchSourceTimer?

    // Target active-connection & serialized OS-bond verification state
    private var targetGeneration: UInt64 = 0
    private var osPairedDeviceNames: Set<String> = []
    private var targetConnectBackoffSeconds: TimeInterval = BleProximityMonitor.initialConnectBackoffSeconds
    private var nextTargetConnectAllowedAt: Date = .distantPast
    private var targetConnectStartedAt: Date?
    private var lastTargetConnectedAt: Date?
    private var activeBondCheck: TargetBondCheckSession?
    private var bondCheckCompletedForTargetID: UUID?
    private var pendingBondCheckAfterMetadata: Bool = false
    private var metadataDrainWorkItem: DispatchWorkItem?
    private var offlineBondFallbackWorkItem: DispatchWorkItem?
    private var requestedTargetMetadataID: UUID?
    private var isTargetMetadataDiscoveryInFlight: Bool = false

    // Picker discovery & bounded GATT probe state
    private var discoveredDevices: [UUID: DiscoveredBleDevice] = [:]
    private var systemConnectedIDs: Set<UUID> = []
    private var advertisedNames: [UUID: String] = [:]
    private var continuityCategories: [UUID: String] = [:]
    private var gattMetadataCache: [UUID: ResolvedGattMetadata] = [:]
    private var probeQueue: [ProbeQueueItem] = []
    private var activeProbes: [UUID: GattProbeSession] = [:]

    private let onBluetoothStateChanged: @Sendable (BluetoothPowerState) -> Void
    private let onTargetRssiSample: @Sendable (Int, Date) -> Void
    private let onDiscoveredDevicesChanged: @Sendable ([DiscoveredBleDevice]) -> Void
    private let onTargetNameResolved: @Sendable (UUID, String) -> Void
    private let onTargetBondVerified: @Sendable (UUID, UInt64) -> Void
    private let onTargetBondLost: @Sendable (UUID, UInt64) -> Void
    private let onPairingStateChanged: @Sendable (UUID, UInt64, TargetPairingState) -> Void

    init(
        onBluetoothStateChanged: @escaping @Sendable (BluetoothPowerState) -> Void,
        onTargetRssiSample: @escaping @Sendable (Int, Date) -> Void,
        onDiscoveredDevicesChanged: @escaping @Sendable ([DiscoveredBleDevice]) -> Void,
        onTargetNameResolved: @escaping @Sendable (UUID, String) -> Void,
        onTargetBondVerified: @escaping @Sendable (UUID, UInt64) -> Void,
        onTargetBondLost: @escaping @Sendable (UUID, UInt64) -> Void,
        onPairingStateChanged: @escaping @Sendable (UUID, UInt64, TargetPairingState) -> Void
    ) {
        self.onBluetoothStateChanged = onBluetoothStateChanged
        self.onTargetRssiSample = onTargetRssiSample
        self.onDiscoveredDevicesChanged = onDiscoveredDevicesChanged
        self.onTargetNameResolved = onTargetNameResolved
        self.onTargetBondVerified = onTargetBondVerified
        self.onTargetBondLost = onTargetBondLost
        self.onPairingStateChanged = onPairingStateChanged
        super.init()
    }

    func start() {
        bleQueue.async { [weak self] in
            guard let self, self.centralManager == nil else { return }
            self.centralManager = CBCentralManager(
                delegate: self,
                queue: self.bleQueue,
                options: [CBCentralManagerOptionShowPowerAlertKey: false]
            )
            self.logger.info("CoreBluetooth central manager initialized")
        }
    }

    func stop() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.cancelActiveBondCheck()
            self.cancelMetadataDrainTimeout()
            self.cancelOfflineBondFallback()
            self.stopConnectedPollTimer()
            self.cancelAllPickerProbes(disconnectNonTarget: true)
            if self.isScanning {
                self.centralManager?.stopScan()
                self.isScanning = false
            }
            self.resetActiveLinkState()
            self.isTargetMetadataDiscoveryInFlight = false
            self.pendingBondCheckAfterMetadata = false
            self.disconnectTargetPeripheralIfNeeded()
            self.targetPeripheral?.delegate = nil
            self.targetPeripheral = nil
            self.logger.info("CoreBluetooth monitor stopped")
        }
    }

    func setTargetDeviceID(
        _ id: UUID?,
        bondedID: UUID?,
        generation: UInt64,
        osPairedDeviceNames: Set<String>
    ) {
        bleQueue.async { [weak self] in
            guard let self else { return }
            let previousBonded = self.bondedDeviceID
            let uuidChanged = (self.targetDeviceID != id)
            let generationChanged = (self.targetGeneration != generation)
            let selectionChanged = uuidChanged || generationChanged

            self.targetGeneration = generation
            self.osPairedDeviceNames = osPairedDeviceNames
            self.bondedDeviceID = (id != nil && bondedID == id) ? bondedID : nil

            var shouldFlushConnectionForReselection = false
            if selectionChanged {
                shouldFlushConnectionForReselection = !uuidChanged
                    && (self.activeBondCheck != nil || self.isTargetMetadataDiscoveryInFlight || self.pendingBondCheckAfterMetadata)
                self.cancelActiveBondCheck()
                self.cancelMetadataDrainTimeout()
                self.cancelOfflineBondFallback()
                self.pendingBondCheckAfterMetadata = false
                self.bondCheckCompletedForTargetID = nil
            }

            if uuidChanged {
                self.disconnectTargetPeripheralIfNeeded()
                self.targetPeripheral?.delegate = nil
                self.targetPeripheral = nil
                self.targetDeviceID = id
                self.resetActiveLinkState()
                self.lastTargetRssiDeliveredAt = .distantPast
                self.requestedTargetMetadataID = nil
                self.isTargetMetadataDiscoveryInFlight = false
                self.resetTargetConnectBackoff()
                self.logger.info("Target BLE device updated (configured: \(id != nil), bonded: \(self.bondedDeviceID != nil))")
            } else if selectionChanged {
                // User explicitly re-selected the same UUID (for example after pairing in Bluetooth Settings).
                // If any GATT read was already in flight, flush the connection cleanly so stale
                // CoreBluetooth callbacks cannot land in the replacement generation.
                if shouldFlushConnectionForReselection {
                    self.disconnectTargetPeripheralIfNeeded()
                    self.resetActiveLinkState()
                    self.isTargetMetadataDiscoveryInFlight = false
                    self.nextTargetConnectAllowedAt = .distantPast
                }
                self.logger.info("Target BLE device re-selected; re-checking OS bond state")
            }

            if selectionChanged, let id, self.bondedDeviceID == nil,
               self.centralManager?.state == .poweredOn, self.scanMode == .active {
                self.scheduleOfflineBondFallback(for: id, generation: generation)
            }

            if !uuidChanged && previousBonded != self.bondedDeviceID && self.isPickerActive {
                if let peripheral = self.targetPeripheral, let id {
                    let existing = self.discoveredDevices[id]
                    self.upsertPickerDevice(
                        peripheral: peripheral,
                        rssi: existing?.rssi,
                        advertisedName: self.advertisedNames[id],
                        continuityCategory: self.continuityCategories[id],
                        isApple: existing?.isAppleDevice ?? true,
                        isSystemConnected: self.systemConnectedIDs.contains(id) || peripheral.state == .connected,
                        at: Date()
                    )
                    self.publishPickerDevices(force: true)
                }
            }

            if !uuidChanged && selectionChanged && !shouldFlushConnectionForReselection,
               let peripheral = self.targetPeripheral,
               peripheral.identifier == id,
               peripheral.state == .connected {
                self.startTargetBondCheckIfNeeded(on: peripheral)
            } else {
                self.reacquireTargetPeripheral(initiateConnectIfActive: true)
            }
            self.applyScanningState(forceRestart: false)
        }
    }

    func setScanMode(_ mode: ScanMode) {
        bleQueue.async { [weak self] in
            guard let self else { return }
            let previousMode = self.scanMode
            let forceRestart = (mode == .reconnect)
            let resolvedMode: ScanMode = (mode == .reconnect) ? .active : mode
            self.scanMode = resolvedMode

            if forceRestart {
                self.cancelActiveBondCheck()
                self.cancelMetadataDrainTimeout()
                // Silently re-verify already-bonded targets after wake/resume, but do NOT re-trigger
                // failed auth probes on confirmed-unbonded targets until an explicit Refresh or selection.
                if let targetID = self.targetDeviceID, self.bondedDeviceID == targetID {
                    self.bondCheckCompletedForTargetID = nil
                }
                self.resetActiveLinkState()
                self.isTargetMetadataDiscoveryInFlight = false
                self.pendingBondCheckAfterMetadata = false
                self.disconnectTargetPeripheralIfNeeded()
                self.targetPeripheral?.delegate = nil
                self.targetPeripheral = nil
                self.resetTargetConnectBackoff()
                self.reacquireTargetPeripheral(initiateConnectIfActive: true)
            } else if resolvedMode == .stopped {
                let hadPendingCheck = (self.activeBondCheck != nil || self.offlineBondFallbackWorkItem != nil || self.pendingBondCheckAfterMetadata)
                self.cancelActiveBondCheck()
                self.cancelMetadataDrainTimeout()
                self.cancelOfflineBondFallback()
                self.resetActiveLinkState()
                self.isTargetMetadataDiscoveryInFlight = false
                self.pendingBondCheckAfterMetadata = false
                self.disconnectTargetPeripheralIfNeeded()
                if hadPendingCheck, let id = self.targetDeviceID, self.bondedDeviceID != id {
                    self.onPairingStateChanged(id, self.targetGeneration, .unverified("Bluetooth monitoring is currently paused."))
                }
            } else if previousMode == .lowPowerBackoff && resolvedMode == .active {
                self.nextTargetConnectAllowedAt = .distantPast
                self.triggerImmediateTargetProbe()
            }

            self.applyScanningState(forceRestart: forceRestart)
        }
    }

    /// While the popover is open, keeps the live reading moving even when Activity Guard has backed
    /// off and the iPhone isn't connected. Unlike the picker, this never connects to other devices.
    func setPopoverOpen(_ open: Bool) {
        bleQueue.async { [weak self] in
            guard let self, self.isPopoverOpen != open else { return }
            self.isPopoverOpen = open
            self.applyScanningState(forceRestart: false)
        }
    }

    func setPickerActive(_ active: Bool) {
        bleQueue.async { [weak self] in
            guard let self else { return }
            guard self.isPickerActive != active else { return }
            self.isPickerActive = active
            if active {
                self.seedConnectedPeripheralsIntoPicker()
                self.publishPickerDevices(force: true)
                self.drainProbeQueue()
            } else {
                self.cancelAllPickerProbes(disconnectNonTarget: true)
                self.discoveredDevices.removeAll()
                self.advertisedNames.removeAll()
                self.continuityCategories.removeAll()
                self.systemConnectedIDs.removeAll()
                self.pruneNonTargetGattCache()
            }
            self.applyScanningState(forceRestart: false)
        }
    }

    func triggerManualRefresh(osPairedDeviceNames: Set<String>) {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.osPairedDeviceNames = osPairedDeviceNames
            self.cancelActiveBondCheck()
            self.cancelMetadataDrainTimeout()
            self.cancelOfflineBondFallback()
            self.bondCheckCompletedForTargetID = nil
            self.resetActiveLinkState()
            self.isTargetMetadataDiscoveryInFlight = false
            self.pendingBondCheckAfterMetadata = false
            self.disconnectTargetPeripheralIfNeeded()
            self.targetPeripheral?.delegate = nil
            self.targetPeripheral = nil
            self.resetTargetConnectBackoff()
            if let id = self.targetDeviceID, self.bondedDeviceID == nil,
               self.centralManager?.state == .poweredOn, self.scanMode == .active {
                self.onPairingStateChanged(id, self.targetGeneration, .checking)
                self.scheduleOfflineBondFallback(for: id, generation: self.targetGeneration)
            }
            self.reacquireTargetPeripheral(initiateConnectIfActive: true)
            if self.isPickerActive {
                self.cancelAllPickerProbes(disconnectNonTarget: true)
                self.gattMetadataCache.removeAll()
                self.discoveredDevices.removeAll()
                self.advertisedNames.removeAll()
                self.continuityCategories.removeAll()
                self.systemConnectedIDs.removeAll()
                self.seedConnectedPeripheralsIntoPicker()
                self.publishPickerDevices(force: true)
                self.drainProbeQueue()
            }
            self.applyScanningState(forceRestart: true)
        }
    }

    // MARK: - bleQueue Target Acquisition & Active Mode

    private func resetActiveLinkState() {
        isTargetActiveMode = false
        currentConnectionEstablishedAt = nil
        lastRssiForCurrentConnectionAt = nil
    }

    private func resetTargetConnectBackoff() {
        targetConnectBackoffSeconds = Self.initialConnectBackoffSeconds
        nextTargetConnectAllowedAt = .distantPast
        targetConnectStartedAt = nil
        lastTargetConnectedAt = nil
    }

    private func disconnectTargetPeripheralIfNeeded() {
        guard let central = centralManager,
              let peripheral = targetPeripheral,
              central.state == .poweredOn else {
            targetConnectStartedAt = nil
            return
        }
        if peripheral.state == .connected || peripheral.state == .connecting {
            central.cancelPeripheralConnection(peripheral)
        }
        targetConnectStartedAt = nil
    }

    private func reacquireTargetPeripheral(initiateConnectIfActive: Bool) {
        guard let central = centralManager, central.state == .poweredOn, let targetID = targetDeviceID else {
            return
        }

        if let retrieved = central.retrievePeripherals(withIdentifiers: [targetID]).first {
            targetPeripheral = retrieved
            retrieved.delegate = self
            if retrieved.state == .connected {
                if currentConnectionEstablishedAt == nil {
                    currentConnectionEstablishedAt = Date()
                    lastRssiForCurrentConnectionAt = nil
                }
                retrieved.readRSSI()
                startTargetBondCheckIfNeeded(on: retrieved)
            } else if initiateConnectIfActive && scanMode == .active {
                initiateTargetConnection(retrieved, now: Date())
            }
            return
        }

        let connected = central.retrieveConnectedPeripherals(withServices: knownAppleServices)
        if let match = connected.first(where: { $0.identifier == targetID }) {
            targetPeripheral = match
            match.delegate = self
            if match.state == .connected {
                if currentConnectionEstablishedAt == nil {
                    currentConnectionEstablishedAt = Date()
                    lastRssiForCurrentConnectionAt = nil
                }
                match.readRSSI()
                startTargetBondCheckIfNeeded(on: match)
            } else if initiateConnectIfActive && scanMode == .active {
                initiateTargetConnection(match, now: Date())
            }
        }
    }

    private func triggerImmediateTargetProbe() {
        guard let central = centralManager, central.state == .poweredOn, let targetID = targetDeviceID else {
            return
        }
        if targetPeripheral == nil {
            reacquireTargetPeripheral(initiateConnectIfActive: false)
        }
        guard let peripheral = targetPeripheral, peripheral.identifier == targetID else { return }
        peripheral.delegate = self
        if peripheral.state == .connected {
            peripheral.readRSSI()
        } else if peripheral.state == .disconnected {
            initiateTargetConnection(peripheral, now: Date())
        }
    }

    private func initiateTargetConnection(_ peripheral: CBPeripheral, now: Date) {
        guard let central = centralManager, central.state == .poweredOn else { return }
        guard peripheral.state == .disconnected else { return }
        guard now >= nextTargetConnectAllowedAt else { return }

        peripheral.delegate = self
        targetConnectStartedAt = now
        logger.debug("Initiating active BLE connect for target RSSI polling")
        central.connect(peripheral, options: nil)
    }

    private func scheduleOfflineBondFallback(for targetID: UUID, generation: UInt64) {
        cancelOfflineBondFallback()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.targetDeviceID == targetID,
                  self.targetGeneration == generation,
                  self.bondedDeviceID != targetID,
                  self.bondCheckCompletedForTargetID != targetID,
                  self.activeBondCheck == nil else {
                return
            }
            self.offlineBondFallbackWorkItem = nil
            self.onPairingStateChanged(
                targetID,
                generation,
                .unverified("Keep your iPhone nearby to verify Bluetooth pairing, or pair it in macOS Bluetooth Settings.")
            )
        }
        offlineBondFallbackWorkItem = work
        bleQueue.asyncAfter(deadline: .now() + Self.offlineBondCheckFallbackSeconds, execute: work)
    }

    private func cancelOfflineBondFallback() {
        offlineBondFallbackWorkItem?.cancel()
        offlineBondFallbackWorkItem = nil
    }

    private func cancelMetadataDrainTimeout() {
        metadataDrainWorkItem?.cancel()
        metadataDrainWorkItem = nil
    }

    /// Checks the main-thread `IOBluetoothDevice.pairedDevices()` snapshot for a matching non-generic
    /// paired device name (UX convenience corroboration; never relaxes any lock/unlock security guard).
    private func hasIndependentOSPairedMatch(for peripheral: CBPeripheral) -> Bool {
        guard let rawName = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawName.isEmpty,
              !AppleDeviceModels.isGenericDeviceName(rawName) else {
            return false
        }
        return osPairedDeviceNames.contains(rawName.lowercased())
    }

    private func startTargetBondCheckIfNeeded(on peripheral: CBPeripheral) {
        let id = peripheral.identifier
        guard id == targetDeviceID else { return }
        guard bondCheckCompletedForTargetID != id, activeBondCheck == nil else { return }

        cancelOfflineBondFallback()

        // Cancel any overlapping picker probe on the target so GATT discovery never collides.
        probeQueue.removeAll { $0.peripheral.identifier == id }
        if let probeSession = activeProbes.removeValue(forKey: id) {
            probeSession.timeoutWorkItem.cancel()
            if probeSession.hasRequestedServices && !probeSession.servicesDiscovered {
                isTargetMetadataDiscoveryInFlight = true
            }
        }

        if isTargetMetadataDiscoveryInFlight {
            pendingBondCheckAfterMetadata = true
            let generation = targetGeneration
            cancelMetadataDrainTimeout()
            let drainWork = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard self.pendingBondCheckAfterMetadata,
                      self.targetDeviceID == id,
                      self.targetGeneration == generation,
                      self.activeBondCheck == nil,
                      self.bondCheckCompletedForTargetID != id else {
                    return
                }
                self.metadataDrainWorkItem = nil
                self.isTargetMetadataDiscoveryInFlight = false
                self.pendingBondCheckAfterMetadata = false
                if let currentPeripheral = self.targetPeripheral,
                   currentPeripheral.identifier == id,
                   currentPeripheral.state == .connected {
                    self.beginTargetBondCheck(on: currentPeripheral)
                } else if self.bondedDeviceID != id {
                    self.onPairingStateChanged(
                        id,
                        generation,
                        .unverified("Keep your iPhone nearby to verify Bluetooth pairing, or pair it in macOS Bluetooth Settings.")
                    )
                }
            }
            metadataDrainWorkItem = drainWork
            bleQueue.asyncAfter(deadline: .now() + Self.metadataDrainTimeoutSeconds, execute: drainWork)
            return
        }

        beginTargetBondCheck(on: peripheral)
    }

    private func beginTargetBondCheck(on peripheral: CBPeripheral) {
        let id = peripheral.identifier
        guard id == targetDeviceID, peripheral.state == .connected else { return }
        cancelActiveBondCheck()
        cancelMetadataDrainTimeout()
        pendingBondCheckAfterMetadata = false

        let generation = targetGeneration
        let hasOSMatch = hasIndependentOSPairedMatch(for: peripheral)
        let timeoutWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard let current = self.activeBondCheck,
                  current.targetID == id,
                  current.generation == generation else {
                return
            }
            self.logger.debug("Target OS-bond verification timed out")
            let isAppleMobile = BleBondVerificationPolicy.isAppleMobileModelIdentifier(
                self.gattMetadataCache[id]?.modelNumber
            )
            let decision = BleBondVerificationPolicy.evaluate(
                outcome: .encryptionTimedOut,
                isCurrentTimeCharacteristic: true,
                isConfirmedAppleMobileDevice: isAppleMobile,
                hasIndependentOSPairedMatch: current.hasIndependentOSMatch,
                hasFallbackCharacteristic: false,
                wasPreviouslyBonded: self.bondedDeviceID == id
            )
            self.applyBondVerificationDecision(decision, on: peripheral, session: current)
        }

        let session = TargetBondCheckSession(
            targetID: id,
            generation: generation,
            hasIndependentOSMatch: hasOSMatch,
            timeoutWorkItem: timeoutWork
        )
        activeBondCheck = session
        bleQueue.asyncAfter(deadline: .now() + Self.bondCheckTimeoutSeconds, execute: timeoutWork)

        if bondedDeviceID != id {
            onPairingStateChanged(id, generation, .checking)
        }

        peripheral.delegate = self
        peripheral.discoverServices(bondVerificationServices)
    }

    private func advanceBondCheck(on peripheral: CBPeripheral, session: TargetBondCheckSession) {
        guard activeBondCheck === session else { return }

        // 1. Read unauthenticated 180A/2A24 Model Number first (when not cached) so we know
        // whether this peripheral is confirmed Apple mobile hardware before any auth-gated read.
        switch session.modelNumberState {
        case let .ready(char):
            session.modelNumberState = .inFlight
            peripheral.readValue(for: char)
            return
        case .discovering, .inFlight:
            return
        case .absent, .exhausted:
            break
        }

        let isAppleMobile = BleBondVerificationPolicy.isAppleMobileModelIdentifier(
            gattMetadataCache[session.targetID]?.modelNumber
        )

        // Never issue protected GATT reads against peripherals that lack both IOBluetooth pairing
        // corroboration and confirmed Apple mobile model identity.
        guard session.hasIndependentOSMatch || isAppleMobile else {
            let decision = BleBondVerificationPolicy.evaluate(
                outcome: .unsupportedOrOtherError,
                isCurrentTimeCharacteristic: false,
                isConfirmedAppleMobileDevice: false,
                hasIndependentOSPairedMatch: false,
                hasFallbackCharacteristic: false,
                wasPreviouslyBonded: bondedDeviceID == session.targetID
            )
            applyBondVerificationDecision(decision, on: peripheral, session: session)
            return
        }

        switch session.currentTimeState {
        case let .ready(char):
            session.currentTimeState = .inFlight
            session.hasIssuedProtectedRead = true
            peripheral.readValue(for: char)
            return
        case .discovering, .inFlight:
            return
        case .absent, .exhausted:
            break
        }

        // Only fall back to Battery (180F/2A19) when IOBluetooth independently corroborates pairing.
        if session.hasIndependentOSMatch {
            switch session.batteryState {
            case let .ready(char):
                session.batteryState = .inFlight
                session.hasIssuedProtectedRead = true
                peripheral.readValue(for: char)
                return
            case .discovering, .inFlight:
                return
            case .absent, .exhausted:
                break
            }
        }

        let decision = BleBondVerificationPolicy.evaluate(
            outcome: .unsupportedOrOtherError,
            isCurrentTimeCharacteristic: false,
            isConfirmedAppleMobileDevice: isAppleMobile,
            hasIndependentOSPairedMatch: session.hasIndependentOSMatch,
            hasFallbackCharacteristic: false,
            wasPreviouslyBonded: bondedDeviceID == session.targetID
        )
        applyBondVerificationDecision(decision, on: peripheral, session: session)
    }

    private func applyBondVerificationDecision(
        _ decision: BleBondVerificationDecision,
        on peripheral: CBPeripheral,
        session: TargetBondCheckSession
    ) {
        let id = session.targetID
        let generation = session.generation

        switch decision {
        case .verifiedPaired:
            cancelActiveBondCheck()
            bondCheckCompletedForTargetID = id
            // Do not mutate `bondedDeviceID` here; let ProxLockCoordinator validate `generation`
            // and push the authoritative `bondedID` back via `setTargetDeviceID`.
            logger.info("Encrypted iOS link check succeeded (osPairedCorroborated: \(session.hasIndependentOSMatch))")
            onTargetBondVerified(id, generation)

        case .unbondedClearPersisted:
            cancelActiveBondCheck()
            bondCheckCompletedForTargetID = id
            bondedDeviceID = nil
            logger.info("Target BLE device is not OS-bonded (unencrypted link); clearing any persisted bond state")
            onTargetBondLost(id, generation)

        case .tryFallbackCharacteristic:
            advanceBondCheck(on: peripheral, session: session)

        case let .transientUnverified(preservePersistedBond, message):
            cancelActiveBondCheck()
            if preservePersistedBond {
                // Keep existing persisted `.paired` state intact and retry once on next reconnect.
                bondCheckCompletedForTargetID = nil
            } else {
                bondCheckCompletedForTargetID = id
                onPairingStateChanged(id, generation, .unverified(message))
            }
        }
    }

    private func cancelActiveBondCheck() {
        guard let session = activeBondCheck else { return }
        session.timeoutWorkItem.cancel()
        activeBondCheck = nil
    }

    private static func isPeerRemovedPairingError(_ error: Error?) -> Bool {
        guard let cbError = error as? CBError else { return false }
        return cbError.code == .peerRemovedPairingInformation
    }

    private static func isEncryptionTimeoutError(_ error: Error?) -> Bool {
        guard let cbError = error as? CBError else { return false }
        return cbError.code == .encryptionTimedOut
    }

    private static func isAttAuthError(_ error: Error?) -> Bool {
        guard let attError = error as? CBATTError else { return false }
        return attError.code == .insufficientAuthentication
            || attError.code == .insufficientEncryption
            || attError.code == .insufficientAuthorization
    }

    private func handleLostBondIfApplicable(for id: UUID, error: Error?) {
        guard id == targetDeviceID, Self.isPeerRemovedPairingError(error) else { return }
        bondCheckCompletedForTargetID = id
        bondedDeviceID = nil
        logger.warning("Peer removed BLE pairing information; clearing persisted bond state")
        onTargetBondLost(id, targetGeneration)
    }

    private func updateConnectedPollTimer() {
        let shouldRunTimer: Bool
        if targetDeviceID == nil {
            shouldRunTimer = false
        } else if scanMode == .active {
            shouldRunTimer = true
        } else if scanMode == .lowPowerBackoff && targetPeripheral?.state == .connected {
            shouldRunTimer = true
        } else {
            shouldRunTimer = false
        }

        guard shouldRunTimer else {
            stopConnectedPollTimer()
            return
        }
        guard connectedPollTimer == nil else { return }

        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.handleTargetPollTick()
        }
        connectedPollTimer = timer
        timer.resume()
    }

    private func handleTargetPollTick() {
        guard let central = centralManager, central.state == .poweredOn else { return }
        guard let targetID = targetDeviceID else { return }
        guard scanMode == .active || scanMode == .lowPowerBackoff else { return }

        if targetPeripheral == nil {
            reacquireTargetPeripheral(initiateConnectIfActive: scanMode == .active)
        }
        guard let peripheral = targetPeripheral, peripheral.identifier == targetID else { return }

        let now = Date()

        switch peripheral.state {
        case .connected:
            if currentConnectionEstablishedAt == nil {
                currentConnectionEstablishedAt = now
                lastRssiForCurrentConnectionAt = nil
            }
            let watchdogAnchor = lastRssiForCurrentConnectionAt ?? currentConnectionEstablishedAt ?? now
            let silenceSeconds = now.timeIntervalSince(watchdogAnchor)

            if silenceSeconds >= Self.activeReadRssiIntervalSeconds {
                peripheral.delegate = self
                peripheral.readRSSI()
            }

            if isTargetActiveMode && silenceSeconds >= Self.activeStaleLinkFallbackSeconds {
                logger.info("Active BLE RSSI stalled; resuming passive scan fallback")
                isTargetActiveMode = false
                applyScanningState(forceRestart: false)
            }

            if scanMode == .active
                && activeBondCheck == nil
                && silenceSeconds >= Self.activeStaleLinkResetSeconds {
                logger.debug("Resetting unresponsive connected target link for clean reconnect")
                resetActiveLinkState()
                isTargetMetadataDiscoveryInFlight = false
                central.cancelPeripheralConnection(peripheral)
                scheduleTargetConnectBackoff(from: now)
                applyScanningState(forceRestart: false)
            }

        case .disconnected:
            if isTargetActiveMode || currentConnectionEstablishedAt != nil {
                resetActiveLinkState()
                applyScanningState(forceRestart: false)
            }
            if scanMode == .active {
                initiateTargetConnection(peripheral, now: now)
            } else {
                updateConnectedPollTimer()
            }

        case .connecting:
            if let started = targetConnectStartedAt,
               now.timeIntervalSince(started) >= Self.connectingStallTimeoutSeconds {
                logger.debug("Cancelling stalled target BLE connect attempt after timeout")
                central.cancelPeripheralConnection(peripheral)
                targetConnectStartedAt = nil
                scheduleTargetConnectBackoff(from: now)
            }

        case .disconnecting:
            break

        @unknown default:
            break
        }
    }

    private func scheduleTargetConnectBackoff(from now: Date) {
        nextTargetConnectAllowedAt = now.addingTimeInterval(targetConnectBackoffSeconds)
        targetConnectBackoffSeconds = min(Self.maxConnectBackoffSeconds, targetConnectBackoffSeconds * 2.0)
    }

    private func stopConnectedPollTimer() {
        connectedPollTimer?.cancel()
        connectedPollTimer = nil
    }

    // MARK: - bleQueue Picker Discovery & Bounded GATT Probing

    private func pruneNonTargetGattCache() {
        let keepID = targetDeviceID
        gattMetadataCache = gattMetadataCache.filter { key, _ in
            key == keepID
        }
    }

    private func seedConnectedPeripheralsIntoPicker() {
        guard let central = centralManager, central.state == .poweredOn else { return }
        let now = Date()

        let osConnected = central.retrieveConnectedPeripherals(withServices: knownAppleServices)
        systemConnectedIDs = Set(osConnected.map(\.identifier))

        var candidates = osConnected
        if let targetID = targetDeviceID {
            let saved = central.retrievePeripherals(withIdentifiers: [targetID])
            for peripheral in saved where !candidates.contains(where: { $0.identifier == peripheral.identifier }) {
                candidates.append(peripheral)
            }
        }

        for peripheral in candidates {
            let isOSConnected = systemConnectedIDs.contains(peripheral.identifier)
            let existingRssi = discoveredDevices[peripheral.identifier]?.rssi
            upsertPickerDevice(
                peripheral: peripheral,
                rssi: existingRssi,
                advertisedName: advertisedNames[peripheral.identifier],
                continuityCategory: continuityCategories[peripheral.identifier],
                isApple: true,
                isSystemConnected: isOSConnected,
                at: now
            )

            if peripheral.state == .connected {
                peripheral.delegate = self
                peripheral.readRSSI()
            }
            enqueueGattProbeIfEligible(
                peripheral,
                prioritize: isOSConnected || peripheral.identifier == targetDeviceID,
                rssi: existingRssi ?? -60
            )
        }
    }

    private func upsertPickerDevice(
        peripheral: CBPeripheral,
        rssi: Int?,
        advertisedName: String?,
        continuityCategory: String?,
        isApple: Bool,
        isSystemConnected: Bool,
        at now: Date
    ) {
        let id = peripheral.identifier
        let existing = discoveredDevices[id]
        let gatt = gattMetadataCache[id]
        let mergedCategory = continuityCategory ?? continuityCategories[id] ?? existing?.continuityCategory
        let mergedAdvName = advertisedName ?? advertisedNames[id]
        let mergedIsApple = isApple || (existing?.isAppleDevice ?? false)
        let mergedConnected = isSystemConnected || systemConnectedIDs.contains(id) || peripheral.state == .connected
        let isBonded = (bondedDeviceID == id)

        let composed = AppleContinuityParser.composeDisplayName(
            uuid: id,
            gattName: gatt?.deviceName,
            modelNumber: gatt?.modelNumber,
            peripheralName: peripheral.name,
            advertisedName: mergedAdvName,
            continuityCategory: mergedCategory,
            isApple: mergedIsApple
        )

        let finalName: String
        let finalIsNamed: Bool
        if let existing, existing.isNamedDevice && !composed.isNamed {
            finalName = existing.name
            finalIsNamed = true
        } else {
            finalName = composed.displayName
            finalIsNamed = composed.isNamed
        }

        discoveredDevices[id] = DiscoveredBleDevice(
            id: id,
            name: finalName,
            rssi: rssi ?? existing?.rssi,
            isAppleDevice: mergedIsApple,
            isConnected: mergedConnected,
            lastSeenAt: now,
            modelIdentifier: gatt?.modelNumber ?? existing?.modelIdentifier,
            continuityCategory: mergedCategory,
            isNamedDevice: finalIsNamed,
            isBonded: isBonded
        )
    }

    private func enqueueGattProbeIfEligible(_ peripheral: CBPeripheral, prioritize: Bool, rssi: Int) {
        guard isPickerActive else { return }
        let id = peripheral.identifier
        guard activeProbes[id] == nil else { return }
        guard activeBondCheck?.targetID != id else { return }
        if id == targetDeviceID && isTargetMetadataDiscoveryInFlight { return }

        if let cached = gattMetadataCache[id] {
            let hasUsefulMetadata = (cached.modelNumber != nil)
            let stillFresh = Date().timeIntervalSince(cached.lastProbedAt) < Self.probeCooldownSeconds
            if hasUsefulMetadata || stillFresh {
                return
            }
        }

        if let existingIndex = probeQueue.firstIndex(where: { $0.peripheral.identifier == id }) {
            let current = probeQueue[existingIndex]
            if (prioritize && !current.prioritize) || rssi > current.rssi {
                probeQueue[existingIndex] = ProbeQueueItem(
                    peripheral: peripheral,
                    prioritize: prioritize || current.prioritize,
                    rssi: max(rssi, current.rssi)
                )
                sortProbeQueue()
            }
            return
        }

        probeQueue.append(ProbeQueueItem(peripheral: peripheral, prioritize: prioritize, rssi: rssi))
        sortProbeQueue()
        if probeQueue.count > Self.maxProbeQueueSize {
            probeQueue.removeLast(probeQueue.count - Self.maxProbeQueueSize)
        }
        drainProbeQueue()
    }

    private func sortProbeQueue() {
        probeQueue.sort { lhs, rhs in
            if lhs.prioritize != rhs.prioritize { return lhs.prioritize }
            return lhs.rssi > rhs.rssi
        }
    }

    private func drainProbeQueue() {
        guard isPickerActive, let central = centralManager, central.state == .poweredOn else {
            return
        }

        while activeProbes.count < Self.maxConcurrentProbes, !probeQueue.isEmpty {
            let item = probeQueue.removeFirst()
            let peripheral = item.peripheral
            let id = peripheral.identifier
            guard activeProbes[id] == nil, activeBondCheck?.targetID != id else { continue }
            if id == targetDeviceID && isTargetMetadataDiscoveryInFlight { continue }

            let timeoutWork = DispatchWorkItem { [weak self] in
                self?.finishGattProbe(for: id, timedOut: true)
            }
            let wasOSConnected = systemConnectedIDs.contains(id)
            let session = GattProbeSession(
                peripheral: peripheral,
                timeoutWorkItem: timeoutWork,
                wasSystemConnected: wasOSConnected
            )
            activeProbes[id] = session
            bleQueue.asyncAfter(deadline: .now() + Self.probeTimeoutSeconds, execute: timeoutWork)

            peripheral.delegate = self
            if peripheral.state == .connected {
                session.hasRequestedServices = true
                peripheral.readRSSI()
                peripheral.discoverServices(probeServices)
            } else if peripheral.state == .disconnected {
                session.initiatedConnection = true
                central.connect(peripheral, options: nil)
            }
        }
    }

    private func finishGattProbe(for id: UUID, timedOut: Bool) {
        guard let session = activeProbes.removeValue(forKey: id) else { return }
        session.timeoutWorkItem.cancel()

        let now = Date()
        var cached = gattMetadataCache[id] ?? ResolvedGattMetadata(deviceName: nil, modelNumber: nil, lastProbedAt: now)
        cached.lastProbedAt = now
        gattMetadataCache[id] = cached

        let peripheral = session.peripheral
        let keepConnectedForTarget = (id == targetDeviceID && (scanMode == .active || scanMode == .lowPowerBackoff))
        let shouldCancelProbeConnection = session.initiatedConnection
            && !session.wasSystemConnected
            && !systemConnectedIDs.contains(id)
            && !keepConnectedForTarget
        if shouldCancelProbeConnection,
           let central = centralManager,
           central.state == .poweredOn,
           (peripheral.state == .connected || peripheral.state == .connecting) {
            central.cancelPeripheralConnection(peripheral)
        }

        if timedOut {
            logger.debug("GATT picker probe timed out cleanly")
        }

        if isPickerActive {
            publishPickerDevices(force: true)
            drainProbeQueue()
        }
    }

    private func cancelAllPickerProbes(disconnectNonTarget: Bool) {
        probeQueue.removeAll()
        let activeIDs = Array(activeProbes.keys)
        for id in activeIDs {
            guard let session = activeProbes.removeValue(forKey: id) else { continue }
            session.timeoutWorkItem.cancel()
            if disconnectNonTarget {
                let keepConnectedForTarget = (id == targetDeviceID && (scanMode == .active || scanMode == .lowPowerBackoff))
                let shouldCancelProbeConnection = session.initiatedConnection
                    && !session.wasSystemConnected
                    && !systemConnectedIDs.contains(id)
                    && !keepConnectedForTarget
                if shouldCancelProbeConnection,
                   let central = centralManager,
                   central.state == .poweredOn,
                   (session.peripheral.state == .connected || session.peripheral.state == .connecting) {
                    central.cancelPeripheralConnection(session.peripheral)
                }
            }
        }
    }

    // MARK: - Scanning & Publishing

    private func applyScanningState(forceRestart: Bool) {
        guard let central = centralManager else { return }

        guard central.state == .poweredOn else {
            stopConnectedPollTimer()
            if isScanning {
                central.stopScan()
                isScanning = false
            }
            return
        }

        let wantsTargetReadings = scanMode == .active || (scanMode == .lowPowerBackoff && isPopoverOpen)
        let needsTargetPassiveScan = (targetDeviceID != nil && wantsTargetReadings && !isTargetActiveMode)
        let shouldScan = isPickerActive || needsTargetPassiveScan

        if shouldScan {
            if forceRestart && isScanning {
                central.stopScan()
                isScanning = false
            }
            if !isScanning {
                central.scanForPeripherals(
                    withServices: nil,
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
                )
                isScanning = true
            }
        } else if isScanning {
            central.stopScan()
            isScanning = false
        }

        updateConnectedPollTimer()
    }

    private func deliverTargetRssi(_ rssi: Int, at now: Date) {
        guard RssiFilter.isValidSample(rssi) else { return }
        guard now.timeIntervalSince(lastTargetRssiDeliveredAt) >= Self.targetRssiMinInterval else {
            return
        }
        lastTargetRssiDeliveredAt = now
        onTargetRssiSample(rssi, now)
    }

    private func notifyTargetFriendlyNameIfImproved(for peripheral: CBPeripheral) {
        let id = peripheral.identifier
        guard id == targetDeviceID else { return }
        guard let gatt = gattMetadataCache[id], gatt.modelNumber != nil || gatt.deviceName != nil else { return }

        let composed = AppleContinuityParser.composeDisplayName(
            uuid: id,
            gattName: gatt.deviceName,
            modelNumber: gatt.modelNumber,
            peripheralName: peripheral.name,
            advertisedName: advertisedNames[id],
            continuityCategory: continuityCategories[id],
            isApple: true
        )
        if composed.isNamed && !AppleDeviceModels.isGenericDeviceName(composed.displayName) {
            onTargetNameResolved(id, composed.displayName)
        }
    }

    private func publishPickerDevices(force: Bool) {
        guard isPickerActive else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastPickerPublishedAt) >= Self.pickerPublishMinInterval else {
            return
        }
        lastPickerPublishedAt = now

        let cutoff = now.addingTimeInterval(-Self.pickerStaleSeconds)
        discoveredDevices = discoveredDevices.filter { key, device in
            device.isConnected || device.isBonded || key == targetDeviceID || device.lastSeenAt >= cutoff
        }

        let sorted = AppleContinuityParser.sortPickerDevices(
            Array(discoveredDevices.values),
            selectedTargetID: targetDeviceID
        )
        onDiscoveredDevicesChanged(sorted)
    }

    private static func mapBluetoothState(_ state: CBManagerState) -> BluetoothPowerState {
        switch state {
        case .poweredOn:
            return .poweredOn
        case .poweredOff:
            return .poweredOff
        case .resetting:
            return .resetting
        case .unauthorized:
            return .unauthorized
        case .unsupported:
            return .unsupported
        case .unknown:
            return .unknown
        @unknown default:
            return .unknown
        }
    }
}

extension BleProximityMonitor: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let mapped = Self.mapBluetoothState(central.state)
        logger.info("CoreBluetooth state changed: \(mapped.rawValue, privacy: .public)")

        if mapped != .poweredOn {
            let hadPendingCheck = (activeBondCheck != nil || offlineBondFallbackWorkItem != nil || pendingBondCheckAfterMetadata)
            cancelActiveBondCheck()
            cancelMetadataDrainTimeout()
            cancelOfflineBondFallback()
            stopConnectedPollTimer()
            cancelAllPickerProbes(disconnectNonTarget: false)
            isScanning = false
            resetActiveLinkState()
            isTargetMetadataDiscoveryInFlight = false
            pendingBondCheckAfterMetadata = false
            targetPeripheral?.delegate = nil
            targetPeripheral = nil
            targetConnectStartedAt = nil
            if hadPendingCheck, let id = targetDeviceID, bondedDeviceID != id {
                onPairingStateChanged(id, targetGeneration, .unverified("Bluetooth is currently unavailable."))
            }
        } else {
            reacquireTargetPeripheral(initiateConnectIfActive: true)
            if isPickerActive {
                seedConnectedPeripheralsIntoPicker()
                publishPickerDevices(force: true)
                drainProbeQueue()
            }
            applyScanningState(forceRestart: true)
        }
        onBluetoothStateChanged(mapped)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let id = peripheral.identifier
        let isTarget = (id == targetDeviceID)

        // O(1) fast drop for non-target devices when picker is closed.
        if !isTarget && !isPickerActive {
            return
        }

        let rssiValue = RSSI.intValue
        let now = Date()

        if isTarget {
            if targetPeripheral == nil {
                targetPeripheral = peripheral
                peripheral.delegate = self
            }
            let activeStreaming: Bool
            if isTargetActiveMode, let lastActive = lastRssiForCurrentConnectionAt {
                activeStreaming = now.timeIntervalSince(lastActive) < Self.activeAdvertSuppressSeconds
            } else {
                activeStreaming = false
            }
            if !activeStreaming {
                deliverTargetRssi(rssiValue, at: now)
            }
            if scanMode == .active, peripheral.state == .disconnected {
                initiateTargetConnection(peripheral, now: now)
            }
        }

        guard isPickerActive else { return }

        let mfgData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let isApple = mfgData.map(AppleContinuityParser.isAppleManufacturerData) ?? false
        let category = mfgData.flatMap(AppleContinuityParser.continuityCategory)
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isOSConnected = systemConnectedIDs.contains(id) || peripheral.state == .connected

        guard isTarget || isApple || isOSConnected else {
            return
        }

        if let advName, !advName.isEmpty {
            advertisedNames[id] = advName
        }
        if let category {
            continuityCategories[id] = category
        }

        let validRssi = RssiFilter.isValidSample(rssiValue) ? rssiValue : discoveredDevices[id]?.rssi
        upsertPickerDevice(
            peripheral: peripheral,
            rssi: validRssi,
            advertisedName: advName,
            continuityCategory: category,
            isApple: isApple,
            isSystemConnected: isOSConnected,
            at: now
        )

        let isConnectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? true
        if AppleContinuityParser.shouldProbeForPicker(
            isTarget: isTarget,
            isSystemConnected: isOSConnected,
            isConnectable: isConnectable,
            isApple: isApple,
            continuityCategory: category,
            rssi: validRssi
        ) {
            let looksLikePhone = (peripheral.name?.localizedCaseInsensitiveContains("iphone") ?? false)
            let prioritize = isTarget || isOSConnected || looksLikePhone
            enqueueGattProbeIfEligible(peripheral, prioritize: prioritize, rssi: validRssi ?? -75)
        }

        publishPickerDevices(force: false)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let id = peripheral.identifier
        let now = Date()
        peripheral.delegate = self

        if id == targetDeviceID {
            targetConnectStartedAt = nil
            lastTargetConnectedAt = now
            currentConnectionEstablishedAt = now
            lastRssiForCurrentConnectionAt = nil
            targetConnectBackoffSeconds = Self.initialConnectBackoffSeconds
            nextTargetConnectAllowedAt = .distantPast
            logger.info("Connected to target BLE peripheral")
            peripheral.readRSSI()
            updateConnectedPollTimer()

            if bondCheckCompletedForTargetID != id && activeBondCheck == nil {
                startTargetBondCheckIfNeeded(on: peripheral)
            } else if gattMetadataCache[id]?.modelNumber == nil
                        && requestedTargetMetadataID != id
                        && !isTargetMetadataDiscoveryInFlight
                        && activeProbes[id] == nil
                        && activeBondCheck == nil {
                requestedTargetMetadataID = id
                isTargetMetadataDiscoveryInFlight = true
                peripheral.discoverServices([deviceInfoServiceUUID])
            }
        }

        if let session = activeProbes[id] {
            session.servicesDiscovered = false
            session.hasRequestedServices = true
            peripheral.readRSSI()
            peripheral.discoverServices(probeServices)
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier
        let now = Date()

        if id == targetDeviceID {
            targetConnectStartedAt = nil
            resetActiveLinkState()
            isTargetMetadataDiscoveryInFlight = false
            pendingBondCheckAfterMetadata = false
            cancelMetadataDrainTimeout()
            cancelActiveBondCheck()
            if gattMetadataCache[id]?.modelNumber == nil {
                requestedTargetMetadataID = nil
            }
            handleLostBondIfApplicable(for: id, error: error)
            scheduleTargetConnectBackoff(from: now)
            logger.debug("Target BLE connect failed; backing off")
            applyScanningState(forceRestart: false)
        }

        if activeProbes[id] != nil {
            finishGattProbe(for: id, timedOut: false)
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier
        let now = Date()

        if id == targetDeviceID {
            targetConnectStartedAt = nil
            resetActiveLinkState()
            isTargetMetadataDiscoveryInFlight = false
            pendingBondCheckAfterMetadata = false
            cancelMetadataDrainTimeout()
            let interruptedSession = (activeBondCheck?.targetID == id) ? activeBondCheck : nil
            cancelActiveBondCheck()
            if gattMetadataCache[id]?.modelNumber == nil {
                requestedTargetMetadataID = nil
            }
            handleLostBondIfApplicable(for: id, error: error)
            if let interruptedSession, !Self.isPeerRemovedPairingError(error) {
                if interruptedSession.hasIssuedProtectedRead {
                    // Retain attempt completion marker so reconnect loops never spam repeated
                    // authentication reads when a link drops mid-probe.
                    bondCheckCompletedForTargetID = id
                    if bondedDeviceID != id {
                        onPairingStateChanged(
                            id,
                            interruptedSession.generation,
                            .unverified("Connection dropped while checking Bluetooth pairing. Pair in macOS Bluetooth Settings and click Refresh.")
                        )
                    }
                } else if bondedDeviceID != id {
                    scheduleOfflineBondFallback(for: id, generation: interruptedSession.generation)
                }
            }

            if let connectedAt = lastTargetConnectedAt,
               now.timeIntervalSince(connectedAt) < Self.rapidDisconnectThresholdSeconds {
                scheduleTargetConnectBackoff(from: now)
            } else {
                nextTargetConnectAllowedAt = now.addingTimeInterval(Self.initialConnectBackoffSeconds)
            }
            logger.debug("Target BLE peripheral disconnected; resuming passive scan")
            applyScanningState(forceRestart: false)
        }

        if activeProbes[id] != nil {
            finishGattProbe(for: id, timedOut: false)
        }
    }
}

extension BleProximityMonitor: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil else { return }
        let rssiValue = RSSI.intValue
        guard RssiFilter.isValidSample(rssiValue) else { return }
        let now = Date()
        let id = peripheral.identifier

        if id == targetDeviceID {
            targetConnectBackoffSeconds = Self.initialConnectBackoffSeconds
            lastRssiForCurrentConnectionAt = now
            if currentConnectionEstablishedAt == nil {
                currentConnectionEstablishedAt = now
            }
            if !isTargetActiveMode && peripheral.state == .connected {
                isTargetActiveMode = true
                logger.info("Entered active BLE RSSI mode for target peripheral")
                applyScanningState(forceRestart: false)
            }
            deliverTargetRssi(rssiValue, at: now)
        }
        if isPickerActive {
            let existing = discoveredDevices[id]
            upsertPickerDevice(
                peripheral: peripheral,
                rssi: rssiValue,
                advertisedName: advertisedNames[id],
                continuityCategory: continuityCategories[id],
                isApple: existing?.isAppleDevice ?? true,
                isSystemConnected: systemConnectedIDs.contains(id) || peripheral.state == .connected,
                at: now
            )
            publishPickerDevices(force: false)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let id = peripheral.identifier
        let services = peripheral.services ?? []

        // 1. Drain any serialized target metadata discovery first so it never collides with bond verification.
        if id == targetDeviceID && isTargetMetadataDiscoveryInFlight {
            isTargetMetadataDiscoveryInFlight = false
            if error == nil {
                for service in services where service.uuid == deviceInfoServiceUUID {
                    peripheral.discoverCharacteristics([modelNumberCharacteristicUUID], for: service)
                }
            } else if gattMetadataCache[id]?.modelNumber == nil {
                requestedTargetMetadataID = nil
            }
            if pendingBondCheckAfterMetadata && bondCheckCompletedForTargetID != id && activeBondCheck == nil {
                beginTargetBondCheck(on: peripheral)
            }
            return
        }

        // 2. Active picker GATT metadata probe path (unauthenticated 180A/1800 only)
        if let session = activeProbes[id] {
            session.hasRequestedServices = false
            guard error == nil, !services.isEmpty else {
                finishGattProbe(for: id, timedOut: false)
                return
            }

            session.servicesDiscovered = true
            session.pendingServiceDiscoveries = 0
            for service in services {
                if service.uuid == genericAccessServiceUUID {
                    session.pendingServiceDiscoveries += 1
                    peripheral.discoverCharacteristics([deviceNameCharacteristicUUID], for: service)
                } else if service.uuid == deviceInfoServiceUUID {
                    session.pendingServiceDiscoveries += 1
                    peripheral.discoverCharacteristics([modelNumberCharacteristicUUID], for: service)
                }
            }
            if session.pendingServiceDiscoveries == 0 {
                finishGattProbe(for: id, timedOut: false)
            }
            return
        }

        // 3. Read-only encrypted OS-bond verification for the selected target
        if let bondSession = activeBondCheck, bondSession.targetID == id {
            guard error == nil, !services.isEmpty else {
                let isAppleMobile = BleBondVerificationPolicy.isAppleMobileModelIdentifier(
                    gattMetadataCache[id]?.modelNumber
                )
                let decision = BleBondVerificationPolicy.evaluate(
                    outcome: .unsupportedOrOtherError,
                    isCurrentTimeCharacteristic: false,
                    isConfirmedAppleMobileDevice: isAppleMobile,
                    hasIndependentOSPairedMatch: bondSession.hasIndependentOSMatch,
                    hasFallbackCharacteristic: false,
                    wasPreviouslyBonded: bondedDeviceID == id
                )
                applyBondVerificationDecision(decision, on: peripheral, session: bondSession)
                return
            }
            for service in services {
                if service.uuid == currentTimeServiceUUID {
                    bondSession.currentTimeState = .discovering
                    peripheral.discoverCharacteristics([currentTimeCharacteristicUUID], for: service)
                } else if service.uuid == batteryServiceUUID {
                    bondSession.batteryState = .discovering
                    peripheral.discoverCharacteristics([batteryLevelCharacteristicUUID], for: service)
                } else if service.uuid == deviceInfoServiceUUID && gattMetadataCache[id]?.modelNumber == nil {
                    requestedTargetMetadataID = id
                    bondSession.modelNumberState = .discovering
                    peripheral.discoverCharacteristics([modelNumberCharacteristicUUID], for: service)
                }
            }
            advanceBondCheck(on: peripheral, session: bondSession)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let id = peripheral.identifier
        let characteristics = service.characteristics ?? []

        // 1. Read-only encrypted OS-bond verification path
        if let bondSession = activeBondCheck, bondSession.targetID == id {
            if service.uuid == deviceInfoServiceUUID {
                if error == nil, let char = characteristics.first(where: { $0.uuid == modelNumberCharacteristicUUID }) {
                    bondSession.modelNumberState = .ready(char)
                } else {
                    bondSession.modelNumberState = .exhausted
                    if gattMetadataCache[id]?.modelNumber == nil {
                        requestedTargetMetadataID = nil
                    }
                }
                advanceBondCheck(on: peripheral, session: bondSession)
                return
            }
            if service.uuid == currentTimeServiceUUID {
                if error == nil, let char = characteristics.first(where: { $0.uuid == currentTimeCharacteristicUUID }) {
                    bondSession.currentTimeState = .ready(char)
                } else {
                    bondSession.currentTimeState = .exhausted
                }
                advanceBondCheck(on: peripheral, session: bondSession)
                return
            }
            if service.uuid == batteryServiceUUID {
                if error == nil, let char = characteristics.first(where: { $0.uuid == batteryLevelCharacteristicUUID }) {
                    bondSession.batteryState = .ready(char)
                } else {
                    bondSession.batteryState = .exhausted
                }
                advanceBondCheck(on: peripheral, session: bondSession)
                return
            }
        }

        // 2. Active picker GATT metadata probe path
        if let session = activeProbes[id] {
            session.pendingServiceDiscoveries = max(0, session.pendingServiceDiscoveries - 1)

            if error == nil {
                for char in characteristics {
                    if char.uuid == deviceNameCharacteristicUUID || char.uuid == modelNumberCharacteristicUUID {
                        session.pendingCharacteristicReads += 1
                        peripheral.readValue(for: char)
                    }
                }
            }

            if session.pendingServiceDiscoveries == 0 && session.pendingCharacteristicReads == 0 {
                finishGattProbe(for: id, timedOut: false)
            }
            return
        }

        // 3. Target model-name upgrade path
        if id == targetDeviceID {
            if error == nil {
                for char in characteristics where char.uuid == modelNumberCharacteristicUUID {
                    peripheral.readValue(for: char)
                }
            } else if gattMetadataCache[id]?.modelNumber == nil {
                requestedTargetMetadataID = nil
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let id = peripheral.identifier
        let now = Date()

        // 1. Read-only encrypted OS-bond verification probes (Current Time / Battery).
        // Payload bytes are intentionally discarded without inspection or logging; only encrypted
        // read success vs ATT authentication/encryption error is evaluated.
        if characteristic.uuid == currentTimeCharacteristicUUID || characteristic.uuid == batteryLevelCharacteristicUUID {
            guard let bondSession = activeBondCheck, bondSession.targetID == id else {
                return
            }

            let isCurrentTime = (characteristic.uuid == currentTimeCharacteristicUUID)
            if isCurrentTime {
                guard case .inFlight = bondSession.currentTimeState else { return }
                bondSession.currentTimeState = .exhausted
            } else {
                guard case .inFlight = bondSession.batteryState else { return }
                bondSession.batteryState = .exhausted
            }

            let outcome: BleBondProbeOutcome
            if error == nil {
                outcome = .succeeded
            } else if Self.isPeerRemovedPairingError(error) {
                outcome = .peerRemovedPairing
            } else if Self.isAttAuthError(error) {
                outcome = .authRejected
            } else if Self.isEncryptionTimeoutError(error) {
                outcome = .encryptionTimedOut
            } else {
                outcome = .unsupportedOrOtherError
            }

            let hasFallback: Bool
            if isCurrentTime {
                switch bondSession.batteryState {
                case .discovering, .ready:
                    hasFallback = true
                case .absent, .inFlight, .exhausted:
                    hasFallback = false
                }
            } else {
                hasFallback = false
            }

            let isAppleMobile = BleBondVerificationPolicy.isAppleMobileModelIdentifier(
                gattMetadataCache[id]?.modelNumber
            )
            let decision = BleBondVerificationPolicy.evaluate(
                outcome: outcome,
                isCurrentTimeCharacteristic: isCurrentTime,
                isConfirmedAppleMobileDevice: isAppleMobile,
                hasIndependentOSPairedMatch: bondSession.hasIndependentOSMatch,
                hasFallbackCharacteristic: hasFallback,
                wasPreviouslyBonded: bondedDeviceID == id
            )
            applyBondVerificationDecision(decision, on: peripheral, session: bondSession)
            return
        }

        // 2. Strictly filter unauthenticated metadata parsing to GAP Device Name (2A00) and Model Number (2A24)
        guard characteristic.uuid == deviceNameCharacteristicUUID
                || characteristic.uuid == modelNumberCharacteristicUUID else {
            return
        }
        if error == nil,
           let data = characteristic.value,
           let parsed = AppleContinuityParser.sanitizeGattString(data) {
            var cached = gattMetadataCache[id] ?? ResolvedGattMetadata(deviceName: nil, modelNumber: nil, lastProbedAt: now)
            if characteristic.uuid == deviceNameCharacteristicUUID {
                cached.deviceName = parsed
            } else if characteristic.uuid == modelNumberCharacteristicUUID {
                cached.modelNumber = parsed
            }
            cached.lastProbedAt = now
            gattMetadataCache[id] = cached

            notifyTargetFriendlyNameIfImproved(for: peripheral)

            if isPickerActive {
                let existing = discoveredDevices[id]
                upsertPickerDevice(
                    peripheral: peripheral,
                    rssi: existing?.rssi,
                    advertisedName: advertisedNames[id],
                    continuityCategory: continuityCategories[id],
                    isApple: existing?.isAppleDevice ?? true,
                    isSystemConnected: systemConnectedIDs.contains(id) || peripheral.state == .connected,
                    at: now
                )
                publishPickerDevices(force: true)
            }
        }

        if characteristic.uuid == modelNumberCharacteristicUUID,
           let bondSession = activeBondCheck,
           bondSession.targetID == id,
           case .inFlight = bondSession.modelNumberState {
            bondSession.modelNumberState = .exhausted
            advanceBondCheck(on: peripheral, session: bondSession)
        }

        if let session = activeProbes[id] {
            session.pendingCharacteristicReads = max(0, session.pendingCharacteristicReads - 1)
            if session.pendingServiceDiscoveries == 0 && session.pendingCharacteristicReads == 0 {
                finishGattProbe(for: id, timedOut: false)
            }
        }
    }
}
