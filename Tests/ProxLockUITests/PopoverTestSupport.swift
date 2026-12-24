import AppKit
import Foundation
import Testing
@testable import ProxLockCore
@testable import ProxLockUI

@MainActor
final class MockPopoverCoordinator: ProxLockPopoverCoordinating {
    var snapshot: ProxLockSnapshot
    var discoveredDevices: [DiscoveredBleDevice] = []
    var lastStatusWarning: ProxLockWarning?
    var hasSavedPassword = true
    var isAccessibilityTrusted = true
    var isLaunchAtLoginEnabled = true
    var isAutoUpdateEnabled = false
    var updateState: ProxLockUpdateState = .idle
    var pairingState: TargetPairingState = .paired
    var learnedSignal = LearnedSignal()
    var dismissedSuggestion: RangeSuggestion?

    /// What the popover asked for, in order.
    var log: [String] = []
    var savedConfigs: [ProxLockConfig] = []
    var pauses: [(until: Date?, active: Bool)] = []
    var passwordSaveError: (any Error)?
    var launchAtLoginError: (any Error)?

    init(snapshot: ProxLockSnapshot) {
        self.snapshot = snapshot
        if snapshot.config.selectedDeviceID == nil { pairingState = .unconfigured }
    }

    func setPickerVisible(_ visible: Bool) { log.append("picker \(visible)") }
    func refreshDeviceScan() { log.append("refresh") }
    func selectDevice(id: UUID?, name: String?) {
        log.append(id == nil ? "forget" : "select \(name ?? "")")
        var config = snapshot.config
        config.selectedDeviceID = id
        config.selectedDeviceName = name
        snapshot = snapshot.with(state: id == nil ? .unconfigured : .scanning, config: config)
    }
    func updateConfig(_ transform: (inout ProxLockConfig) -> Void) {
        var config = snapshot.config
        transform(&config)
        savedConfigs.append(config)
        log.append("save")
        snapshot = snapshot.with(config: config)
    }
    func setThresholdDragActive(_ active: Bool) { log.append(active ? "begin" : "end") }
    func dismissSuggestion(_ suggestion: RangeSuggestion) {
        log.append("dismiss")
        dismissedSuggestion = suggestion
    }
    func resetLearnedSignal() {
        log.append("reset learned")
        learnedSignal = LearnedSignal()
        dismissedSuggestion = nil
    }
    func setPauseMode(until: Date?, active: Bool) { pauses.append((until, active)) }
    func setLaunchAtLogin(_ enabled: Bool) throws {
        if let launchAtLoginError { throw launchAtLoginError }
        isLaunchAtLoginEnabled = enabled
    }
    func setAutoUpdate(_ enabled: Bool) { isAutoUpdateEnabled = enabled }
    func saveLoginPassword(utf8Bytes: inout [UInt8]) throws {
        if let passwordSaveError {
            hasSavedPassword = false // the old password is deleted before the new one is added
            throw passwordSaveError
        }
        hasSavedPassword = true
    }
    func clearLoginPassword() throws { hasSavedPassword = false }
    func openBluetoothSettings() { log.append("open Bluetooth") }
    func openBluetoothPrivacySettings() { log.append("open Bluetooth privacy") }
    func openAccessibilitySettings() { log.append("open Accessibility") }
    func openLockScreenSettings() { log.append("open Lock Screen") }
    func handleUpdateAction() { log.append("update") }
    func describeError(_ error: Error) -> String { error.localizedDescription }
}

extension ProxLockSnapshot {
    static func sample(
        _ state: ProxLockState = .presentUnlocked,
        phone: String? = "iPhone 16 Pro",
        rssi: Double? = -58,
        lock: Int = -75,
        unlock: Int = -65,
        bluetooth: BluetoothPowerState = .poweredOn,
        scanMode: ScanMode = .active,
        awaitingDeparture: Bool = false,
        needsDeparture: Bool = false,
        failures: Int = 0,
        isActivitySuppressed: Bool = false,
        typedPasswordDidNotUnlock: Bool = false,
        phoneID: UUID = UUID()
    ) -> ProxLockSnapshot {
        ProxLockSnapshot(
            state: state,
            rawRssi: rssi.map { Int($0.rounded()) },
            smoothedRssi: rssi,
            lastValidSampleAt: rssi == nil ? nil : Date(),
            bluetoothState: bluetooth,
            scanMode: scanMode,
            manualLockAwaitingDeparture: awaitingDeparture,
            requireDepartureBeforeNextUnlock: needsDeparture,
            consecutiveUnconfirmedUnlockAttempts: failures,
            isAutoUnlockLockedOut: failures >= 2,
            isActivitySuppressed: isActivitySuppressed,
            typedPasswordDidNotUnlock: typedPasswordDidNotUnlock,
            config: ProxLockConfig(
                lockThreshold: lock,
                unlockThreshold: unlock,
                selectedDeviceID: phone == nil ? nil : phoneID,
                selectedDeviceName: phone
            )
        )
    }

    func with(state: ProxLockState? = nil, config: ProxLockConfig) -> ProxLockSnapshot {
        ProxLockSnapshot(
            state: state ?? self.state,
            rawRssi: rawRssi,
            smoothedRssi: smoothedRssi,
            lastValidSampleAt: lastValidSampleAt,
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
}

extension DiscoveredBleDevice {
    static func sample(_ name: String, id: UUID = UUID(), rssi: Int? = -60, isBonded: Bool = false) -> DiscoveredBleDevice {
        DiscoveredBleDevice(
            id: id, name: name, rssi: rssi, isAppleDevice: true, isConnected: true,
            lastSeenAt: Date(), isNamedDevice: true, isBonded: isBonded
        )
    }
}

/// A popover in a window that is never shown, so mouse positions convert as they do in the app.
@MainActor
struct PopoverHarness {
    private final class Backdrop: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
        }
    }

    /// A window that is never shown counts as inactive and not Retina, and system controls then draw
    /// grey and blurred.
    private final class ActiveWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var backingScaleFactor: CGFloat { 2 }
        @objc var hasKeyAppearance: Bool { true }
    }

    let vc: PopoverViewController
    let coordinator: MockPopoverCoordinator
    let window: NSWindow

    init(
        _ snapshot: ProxLockSnapshot = .sample(),
        appearance: NSAppearance.Name = .aqua,
        now: Date? = nil,
        configure: (MockPopoverCoordinator) -> Void = { _ in }
    ) {
        _ = NSApplication.shared
        coordinator = MockPopoverCoordinator(snapshot: snapshot)
        configure(coordinator)
        vc = PopoverViewController(coordinator: coordinator)
        if let now { vc.now = { now } }
        window = ActiveWindow(
            contentRect: NSRect(x: 0, y: 0, width: PopoverViewController.popoverWidth, height: 200),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let backdrop = Backdrop()
        backdrop.addSubview(vc.view)
        window.contentView = backdrop
        vc.popoverWillOpen()
        layout()
    }

    @discardableResult
    func layout() -> NSSize {
        let size = vc.updatePreferredContentSize()
        window.setContentSize(size)
        vc.view.frame = NSRect(origin: .zero, size: size)
        vc.view.layoutSubtreeIfNeeded()
        return size
    }

    func render(_ snapshot: ProxLockSnapshot? = nil) {
        if let snapshot { coordinator.snapshot = snapshot }
        vc.render(snapshot: coordinator.snapshot)
        layout()
    }

    /// The middle of a handle, or of the gap, in window coordinates.
    func center(of part: ProximityRangeBarView.Part) -> NSPoint {
        let handle = vc.rangeBar.handle(for: part)
        return handle.convert(NSPoint(x: handle.bounds.midX, y: 15), to: nil)
    }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    /// Presses the mouse on a part and returns a function that drags it by a number of dB from there.
    func press(_ part: ProximityRangeBarView.Part) throws -> (Double) throws -> Void {
        let start = center(of: part)
        let handle = vc.rangeBar.handle(for: part)
        handle.mouseDown(with: try mouse(.leftMouseDown, at: start))
        let pointsPerDb = Double(vc.rangeBar.bounds.width) / (ProximityRangeBarView.maxDbm - ProximityRangeBarView.minDbm)
        return { db in
            handle.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x + db * pointsPerDb, y: start.y)))
        }
    }

    func release(_ part: ProximityRangeBarView.Part) throws {
        vc.rangeBar.handle(for: part).mouseUp(with: try mouse(.leftMouseUp, at: center(of: part)))
    }

    func png() throws -> Data {
        let view = try #require(window.contentView)
        let rep = try #require(NSBitmapImageRep( // twice the size, as on a Retina display
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}
