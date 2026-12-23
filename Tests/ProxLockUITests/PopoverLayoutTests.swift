import AppKit
import Foundation
import Testing
@testable import ProxLockCore
@testable import ProxLockUI

@MainActor
private final class MockPopoverCoordinator: ProxLockPopoverCoordinating {
    var snapshot: ProxLockSnapshot
    var discoveredDevices: [DiscoveredBleDevice]
    var lastStatusWarning: String?
    var hasSavedPassword: Bool
    var isAccessibilityTrusted: Bool
    var isLaunchAtLoginEnabled: Bool
    var isAutoUpdateEnabled = false
    var updateState: ProxLockUpdateState
    var pairingState: TargetPairingState
    var bluetoothSettingsOpenCount: Int = 0
    var bluetoothPrivacySettingsOpenCount: Int = 0
    var savedConfigs: [ProxLockConfig] = []
    /// What the popover asked for during a drag, in order.
    var dragLog: [String] = []
    var passwordSaveError: (any Error)?

    init(
        snapshot: ProxLockSnapshot,
        discoveredDevices: [DiscoveredBleDevice] = [],
        lastStatusWarning: String? = nil,
        hasSavedPassword: Bool = false,
        isAccessibilityTrusted: Bool = false,
        isLaunchAtLoginEnabled: Bool = false,
        updateState: ProxLockUpdateState = .idle,
        pairingState: TargetPairingState? = nil
    ) {
        self.snapshot = snapshot
        self.discoveredDevices = discoveredDevices
        self.lastStatusWarning = lastStatusWarning
        self.hasSavedPassword = hasSavedPassword
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isLaunchAtLoginEnabled = isLaunchAtLoginEnabled
        self.updateState = updateState
        if let pairingState {
            self.pairingState = pairingState
        } else if snapshot.config.selectedDeviceID == nil {
            self.pairingState = .unconfigured
        } else {
            // Default configured mocks to `.paired` so baseline compact geometry tests match steady state;
            // unpaired/unverified states are tested explicitly in `unpairedPairingRowLayoutAndCollapse`.
            self.pairingState = .paired
        }
    }

    func refreshDeviceScan() {}
    func selectDevice(id: UUID?, name: String?) {}
    func updateConfig(_ transform: (inout ProxLockConfig) -> Void) {
        var config = snapshot.config
        transform(&config)
        savedConfigs.append(config)
        dragLog.append("save")
    }
    func setThresholdDragActive(_ active: Bool) { dragLog.append(active ? "begin" : "end") }
    func setPauseMode(until: Date?, active: Bool) {}
    func setLaunchAtLogin(_ enabled: Bool) throws { isLaunchAtLoginEnabled = enabled }
    func setAutoUpdate(_ enabled: Bool) { isAutoUpdateEnabled = enabled }
    func saveLoginPassword(utf8Bytes: inout [UInt8]) throws {
        if let passwordSaveError {
            hasSavedPassword = false // the old password is deleted before the new one is added
            throw passwordSaveError
        }
        hasSavedPassword = true
    }
    func clearLoginPassword() throws { hasSavedPassword = false }
    func openBluetoothSettings() { bluetoothSettingsOpenCount += 1 }
    func openBluetoothPrivacySettings() { bluetoothPrivacySettingsOpenCount += 1 }
    func openAccessibilitySettings() {}
    func handleUpdateAction() {}
    func describeError(_ error: Error) -> String { error.localizedDescription }
}

private final class SnapshotBackdropView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

@MainActor
@Suite("PopoverViewController AppKit Layout")
struct PopoverLayoutTests {
    private static func ensureAppInitialized() {
        _ = NSApplication.shared
    }

    private static func makeSnapshot(
        state: ProxLockState = .unconfigured,
        deviceID: UUID? = nil,
        deviceName: String? = nil,
        rawRssi: Int? = nil,
        smoothedRssi: Double? = nil,
        bluetoothState: BluetoothPowerState = .poweredOn,
        isAutoUnlockLockedOut: Bool = false,
        consecutiveFailures: Int = 0,
        typedPasswordDidNotUnlock: Bool = false
    ) -> ProxLockSnapshot {
        let config = ProxLockConfig(
            lockThreshold: -75,
            unlockThreshold: -65,
            lockDelaySeconds: 3,
            selectedDeviceID: deviceID,
            selectedDeviceName: deviceName
        )
        return ProxLockSnapshot(
            state: state,
            rawRssi: rawRssi,
            smoothedRssi: smoothedRssi,
            lastValidSampleAt: rawRssi != nil ? Date() : nil,
            bluetoothState: bluetoothState,
            scanMode: .active,
            manualLockAwaitingDeparture: false,
            requireDepartureBeforeNextUnlock: false,
            consecutiveUnconfirmedUnlockAttempts: consecutiveFailures,
            isAutoUnlockLockedOut: isAutoUnlockLockedOut,
            isActivitySuppressed: false,
            typedPasswordDidNotUnlock: typedPasswordDidNotUnlock,
            config: config
        )
    }

    private static func layoutForTesting(_ vc: PopoverViewController) -> (root: NSView, size: NSSize) {
        ensureAppInitialized()
        _ = vc.view
        let size = vc.updatePreferredContentSize()
        vc.view.frame = NSRect(origin: .zero, size: size)
        vc.view.layoutSubtreeIfNeeded()
        return (vc.view, size)
    }

    /// The part of a control that is drawn; some button styles have a wider frame than that.
    private static func drawnRect(of control: NSView, in root: NSView) -> NSRect {
        control.superview?.convert(control.alignmentRect(forFrame: control.frame), to: root) ?? .zero
    }

    private static func visibleInteractiveControls(in vc: PopoverViewController, includeClearPassword: Bool) -> [(String, NSView)] {
        var controls: [(String, NSView)] = [
            ("pauseControl", vc.pauseControl),
            ("btChip", vc.btChip),
            ("axChip", vc.axChip),
            ("pwChip", vc.pwChip),
            ("settingsToggleButton", vc.settingsToggleButton),
            ("updateButton", vc.updateButton),
            ("quitButton", vc.quitButton)
        ]
        if vc.bluetoothSettingsButton.isDescendant(of: vc.view) && !(vc.bluetoothSettingsButton.superview?.isHidden ?? true) {
            controls.append(("bluetoothSettingsButton", vc.bluetoothSettingsButton))
        }
        if vc.isSettingsExpanded {
            let expandedControls: [(String, NSView)] = [
                ("devicePopup", vc.devicePopup),
                ("scanButton", vc.scanButton),
                ("forgetButton", vc.forgetButton),
                ("lockSlider", vc.lockSlider),
                ("unlockSlider", vc.unlockSlider),
                ("delaySlider", vc.delaySlider),
                ("walkAwayControl", vc.walkAwayControl),
                ("manualGuardSwitch", vc.manualGuardSwitch),
                ("activityGuardSwitch", vc.activityGuardSwitch),
                ("launchAtLoginSwitch", vc.launchAtLoginSwitch),
                ("autoUpdateSwitch", vc.autoUpdateSwitch)
            ]
            controls.append(contentsOf: expandedControls)
            if includeClearPassword {
                controls.append(("clearPasswordButton", vc.clearPasswordButton))
            }
        }
        return controls
    }

    private static func assertGeometryInvariants(
        for vc: PopoverViewController,
        heightRange: ClosedRange<CGFloat>,
        includeClearPassword: Bool
    ) {
        let (root, size) = layoutForTesting(vc)

        #expect(size.width == PopoverViewController.popoverWidth)
        #expect(heightRange.contains(size.height), "Expected fitting height in \(heightRange), got \(size.height)")
        #expect(abs(root.bounds.width - PopoverViewController.popoverWidth) < 0.5)
        #expect(abs(root.bounds.height - size.height) < 0.5)

        // 1. Verify top-level sections in mainStack have sane dimensions and strictly zero overlap.
        let arranged = vc.mainStack.arrangedSubviews
        let expectedSections = vc.isSettingsExpanded ? 6 : 5
        #expect(arranged.count == expectedSections)

        var sectionFrames: [(Int, NSRect)] = []
        for (idx, subview) in arranged.enumerated() {
            let rectInRoot = subview.convert(subview.bounds, to: root)
            #expect(rectInRoot.width >= 290, "Section \(idx) width \(rectInRoot.width) < 290")
            #expect(rectInRoot.height >= 16, "Section \(idx) height \(rectInRoot.height) < 16")
            #expect(rectInRoot.minX >= -0.5 && rectInRoot.maxX <= root.bounds.maxX + 0.5, "Section \(idx) outside X bounds: \(rectInRoot)")
            #expect(rectInRoot.minY >= -0.5 && rectInRoot.maxY <= root.bounds.maxY + 0.5, "Section \(idx) outside Y bounds: \(rectInRoot)")
            sectionFrames.append((idx, rectInRoot))
        }

        for i in 0..<sectionFrames.count {
            for j in (i + 1)..<sectionFrames.count {
                let overlap = sectionFrames[i].1.intersection(sectionFrames[j].1)
                let overlaps = !overlap.isNull && overlap.width > 0.5 && overlap.height > 0.5
                #expect(!overlaps, "Sections \(i) and \(j) overlap: \(sectionFrames[i].1) vs \(sectionFrames[j].1)")
            }
        }

        // 2. Verify every visible interactive control has sane bounds, lies inside root.bounds, and has ZERO overlap.
        let controls = visibleInteractiveControls(in: vc, includeClearPassword: includeClearPassword)
        var controlFrames: [(String, NSRect)] = []
        for (name, control) in controls {
            let rect = drawnRect(of: control, in: root)
            #expect(rect.width >= 14, "\(name) width \(rect.width) < 14")
            #expect(rect.height >= 14, "\(name) height \(rect.height) < 14")
            #expect(rect.minX >= -0.5 && rect.maxX <= root.bounds.maxX + 0.5, "\(name) clipped X: \(rect) in \(root.bounds)")
            #expect(rect.minY >= -0.5 && rect.maxY <= root.bounds.maxY + 0.5, "\(name) clipped Y: \(rect) in \(root.bounds)")
            controlFrames.append((name, rect))
        }

        for i in 0..<controlFrames.count {
            for j in (i + 1)..<controlFrames.count {
                let overlap = controlFrames[i].1.intersection(controlFrames[j].1)
                let overlaps = !overlap.isNull && overlap.width > 0.5 && overlap.height > 0.5
                #expect(!overlaps, "Controls \(controlFrames[i].0) and \(controlFrames[j].0) overlap: \(controlFrames[i].1) vs \(controlFrames[j].1)")
            }
        }

        // 3. Verify key labels never overlap adjacent pills/buttons.
        let labelControlPairs: [(String, NSView, String, NSView)] = [
            ("deviceTitleLabel", vc.deviceTitleLabel, "statusPill", vc.statusPill),
            ("versionLabel", vc.versionLabel, "updateButton", vc.updateButton),
            ("versionLabel", vc.versionLabel, "quitButton", vc.quitButton)
        ]
        for (lName, label, bName, button) in labelControlPairs {
            let lRect = label.convert(label.bounds, to: root)
            let bRect = button.convert(button.bounds, to: root)
            let overlap = lRect.intersection(bRect)
            let overlaps = !overlap.isNull && overlap.width > 0.5 && overlap.height > 0.5
            #expect(!overlaps, "\(lName) overlaps \(bName): \(lRect) vs \(bRect)")
        }
    }

    @Test("Unconfigured first-run popover auto-expands Settings with zero overlap")
    func unconfiguredFirstRunAutoExpands() {
        let coordinator = MockPopoverCoordinator(
            snapshot: Self.makeSnapshot(state: .unconfigured, bluetoothState: .unauthorized),
            hasSavedPassword: false,
            isAccessibilityTrusted: false
        )
        let vc = PopoverViewController(coordinator: coordinator)
        _ = vc.view
        #expect(vc.isSettingsExpanded)
        Self.assertGeometryInvariants(for: vc, heightRange: 410...580, includeClearPassword: false)
    }

    @Test("Configured popover starts compact, toggles expanded cleanly, and handles long iPhone names + Update pill")
    func configuredCompactAndExpandedInvariants() {
        let deviceID = UUID()
        let longName = "Test User's Extra Long iPhone 16 Pro Max Titanium Edition"
        let device = DiscoveredBleDevice(
            id: deviceID,
            name: longName,
            rssi: -58,
            isAppleDevice: true,
            isConnected: true,
            lastSeenAt: Date(),
            modelIdentifier: "iPhone17,2",
            isNamedDevice: true
        )
        let release = ProxLockReleaseManifest(
            version: "0.1.4",
            build: 5,
            minMacOS: "14.0",
            arch: "arm64",
            sha256: String(repeating: "a", count: 64),
            sizeBytes: 2_000_000,
            downloadUrl: "https://github.com/jn04dev/proxlock/releases/download/proxlock-v0.1.4/ProxLock-v0.1.4-arm64.zip"
        )
        let coordinator = MockPopoverCoordinator(
            snapshot: Self.makeSnapshot(
                state: .presentUnlocked,
                deviceID: deviceID,
                deviceName: longName,
                rawRssi: -58,
                smoothedRssi: -58.4,
                bluetoothState: .poweredOn
            ),
            discoveredDevices: [device],
            hasSavedPassword: true,
            isAccessibilityTrusted: true,
            isLaunchAtLoginEnabled: true,
            updateState: .available(release)
        )
        let vc = PopoverViewController(coordinator: coordinator)
        _ = vc.view

        // Configured defaults to compact!
        #expect(!vc.isSettingsExpanded)
        let (_, compactSize) = Self.layoutForTesting(vc)
        Self.assertGeometryInvariants(for: vc, heightRange: 185...290, includeClearPassword: false)

        // Expanding Settings grows smoothly with zero overlap
        vc.setSettingsExpanded(true, animatedResize: true)
        let (_, expandedSize) = Self.layoutForTesting(vc)
        #expect(expandedSize.height > compactSize.height + 160)
        Self.assertGeometryInvariants(for: vc, heightRange: 440...640, includeClearPassword: true)

        // Collapsing shrinks right back to exact compact height
        vc.setSettingsExpanded(false, animatedResize: true)
        #expect(abs(vc.preferredContentSize.height - compactSize.height) <= 1.0)
        Self.assertGeometryInvariants(for: vc, heightRange: 185...290, includeClearPassword: false)
    }

    @Test("Warning banner dynamically resizes preferredContentSize and shrinks back cleanly")
    func warningBannerDynamicResizeInvariants() {
        let deviceID = UUID()
        let coordinator = MockPopoverCoordinator(
            snapshot: Self.makeSnapshot(
                state: .lockedByProxLock,
                deviceID: deviceID,
                deviceName: "Test iPhone",
                rawRssi: -62,
                smoothedRssi: -62.0,
                bluetoothState: .poweredOn,
                isAutoUnlockLockedOut: false
            ),
            hasSavedPassword: true,
            isAccessibilityTrusted: true
        )
        let vc = PopoverViewController(coordinator: coordinator)
        var sizeUpdates: [NSSize] = []
        vc.onPreferredContentSizeChanged = { sizeUpdates.append($0) }

        let (_, baseSize) = Self.layoutForTesting(vc)
        Self.assertGeometryInvariants(for: vc, heightRange: 185...290, includeClearPassword: false)

        let lockedOutSnapshot = Self.makeSnapshot(
            state: .lockedByProxLock,
            deviceID: deviceID,
            deviceName: "Test iPhone",
            rawRssi: -62,
            smoothedRssi: -62.0,
            bluetoothState: .poweredOn,
            isAutoUnlockLockedOut: true,
            consecutiveFailures: 2
        )
        coordinator.snapshot = lockedOutSnapshot
        vc.render(snapshot: lockedOutSnapshot)

        let expandedSize = vc.preferredContentSize
        #expect(expandedSize.height > baseSize.height + 10)
        #expect(sizeUpdates.last == expandedSize)
        Self.assertGeometryInvariants(for: vc, heightRange: 210...360, includeClearPassword: false)

        let normalSnapshot = Self.makeSnapshot(
            state: .presentUnlocked,
            deviceID: deviceID,
            deviceName: "Test iPhone",
            rawRssi: -58,
            smoothedRssi: -58.0,
            bluetoothState: .poweredOn,
            isAutoUnlockLockedOut: false
        )
        coordinator.snapshot = normalSnapshot
        vc.render(snapshot: normalSnapshot)
        #expect(abs(vc.preferredContentSize.height - baseSize.height) <= 1.0)
        Self.assertGeometryInvariants(for: vc, heightRange: 185...290, includeClearPassword: false)
    }

    @Test("Unpaired inline Bluetooth Settings row renders with zero overlap and collapses once paired")
    func unpairedPairingRowLayoutAndCollapse() {
        let deviceID = UUID()
        let snapshot = Self.makeSnapshot(
            state: .presentUnlocked,
            deviceID: deviceID,
            deviceName: "iPhone 12 Pro Max",
            rawRssi: -48,
            smoothedRssi: -48.0,
            bluetoothState: .poweredOn
        )
        let coordinator = MockPopoverCoordinator(
            snapshot: snapshot,
            hasSavedPassword: true,
            isAccessibilityTrusted: true,
            pairingState: .checking
        )
        let vc = PopoverViewController(coordinator: coordinator)
        let (_, checkingSize) = Self.layoutForTesting(vc)
        #expect(vc.bluetoothSettingsButton.isDescendant(of: vc.view))
        #expect(vc.bluetoothSettingsButton.title == "Bluetooth…")
        #expect(vc.bluetoothSettingsButton.isEnabled)
        Self.assertGeometryInvariants(for: vc, heightRange: 210...330, includeClearPassword: false)

        coordinator.pairingState = .unpaired
        vc.render(snapshot: snapshot)
        #expect(vc.bluetoothSettingsButton.isDescendant(of: vc.view))
        #expect(vc.bluetoothSettingsButton.title == "Bluetooth…")
        #expect(vc.pairingStatusLabel.stringValue.contains("Bluetooth Settings"))
        Self.assertGeometryInvariants(for: vc, heightRange: 210...330, includeClearPassword: false)

        coordinator.pairingState = .unverified("Could not confirm a permanent Bluetooth ID.")
        vc.render(snapshot: snapshot)
        #expect(vc.bluetoothSettingsButton.isDescendant(of: vc.view))
        #expect(vc.bluetoothSettingsButton.isEnabled)
        #expect(vc.bluetoothSettingsButton.title == "Bluetooth…")
        Self.assertGeometryInvariants(for: vc, heightRange: 210...330, includeClearPassword: false)

        vc.bluetoothSettingsButton.performClick(nil)
        #expect(coordinator.bluetoothSettingsOpenCount == 1)

        coordinator.pairingState = .paired
        vc.render(snapshot: snapshot)
        #expect(!vc.bluetoothSettingsButton.isDescendant(of: vc.view))
        let (_, pairedSize) = Self.layoutForTesting(vc)
        #expect(pairedSize.height < checkingSize.height - 10)
        Self.assertGeometryInvariants(for: vc, heightRange: 185...290, includeClearPassword: false)
    }

    @Test("Device popup caches identical menu signature and defers replacement while open")
    func devicePopupMenuStabilityAndOpenGuard() async throws {
        Self.ensureAppInitialized()
        let id1 = UUID()
        let id2 = UUID()
        let dev1 = DiscoveredBleDevice(id: id1, name: "Test iPhone (iPhone17,2)", rssi: -59, isAppleDevice: true, isConnected: true, lastSeenAt: Date(), modelIdentifier: "iPhone17,2", isNamedDevice: true)
        let dev2 = DiscoveredBleDevice(id: id2, name: "Office iPhone", rssi: -71, isAppleDevice: true, isConnected: false, lastSeenAt: Date(), isNamedDevice: true)
        let snapshot = Self.makeSnapshot(state: .presentUnlocked, deviceID: id1, deviceName: "Test iPhone (iPhone17,2)", rawRssi: -59, smoothedRssi: -59.0)
        let coordinator = MockPopoverCoordinator(snapshot: snapshot, discoveredDevices: [dev1, dev2])
        let vc = PopoverViewController(coordinator: coordinator)
        _ = vc.view

        let initialMenu = vc.devicePopup.menu
        #expect(initialMenu != nil)

        vc.renderDiscoveredDevices([dev1, dev2], snapshot: snapshot)
        #expect(vc.devicePopup.menu === initialMenu)

        if let menu = initialMenu {
            vc.menuWillOpen(menu)
            #expect(vc.isDeviceMenuOpen)

            let updatedDev1 = DiscoveredBleDevice(id: id1, name: "Test iPhone (iPhone17,2)", rssi: -64, isAppleDevice: true, isConnected: true, lastSeenAt: Date(), modelIdentifier: "iPhone17,2", isNamedDevice: true)
            coordinator.discoveredDevices = [updatedDev1, dev2]
            vc.renderDiscoveredDevices(coordinator.discoveredDevices, snapshot: snapshot)
            #expect(vc.devicePopup.menu === initialMenu)

            vc.menuDidClose(menu)
            #expect(!vc.isDeviceMenuOpen)
            let deadline = Date().addingTimeInterval(0.5)
            while vc.devicePopup.menu === initialMenu && Date() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(vc.devicePopup.menu !== initialMenu)
            #expect(vc.devicePopup.itemTitle(at: 0).contains("-64 dBm"))
        }
    }

    private static func makeExpandedPopover() -> (vc: PopoverViewController, coordinator: MockPopoverCoordinator) {
        let coordinator = MockPopoverCoordinator(
            snapshot: makeSnapshot(state: .presentUnlocked, deviceID: UUID(), deviceName: "Test iPhone", rawRssi: -58, smoothedRssi: -58),
            hasSavedPassword: true,
            isAccessibilityTrusted: true
        )
        let vc = PopoverViewController(coordinator: coordinator)
        _ = vc.view
        vc.setSettingsExpanded(true)
        return (vc, coordinator)
    }

    @Test("Dragging a limit past the other and back moves only what is released, and saves once")
    func thresholdDragPreviewsAndSavesOnce() throws {
        let (vc, coordinator) = Self.makeExpandedPopover()
        func move(_ slider: ThresholdSlider, to value: Int) {
            slider.integerValue = value
            slider.sendAction(slider.action, to: slider.target)
        }

        vc.lockSlider.isDragging = true
        move(vc.lockSlider, to: -58)
        #expect(vc.unlockSlider.integerValue == -53)
        #expect(coordinator.savedConfigs.isEmpty)

        // The 1 Hz refresh must not pull the handles back while the mouse is down.
        vc.render(snapshot: coordinator.snapshot)
        #expect(vc.lockSlider.integerValue == -58)

        move(vc.lockSlider, to: -73)
        #expect(vc.unlockSlider.integerValue == -65)
        vc.lockSlider.isDragging = false
        vc.lockSlider.onDragEnded?()

        let saved = try #require(coordinator.savedConfigs.first)
        #expect(coordinator.savedConfigs.count == 1)
        #expect(saved.lockThreshold == -73)
        #expect(saved.unlockThreshold == -65)

        // Arrow keys and VoiceOver have no drag, so they apply directly.
        move(vc.unlockSlider, to: -60)
        #expect(coordinator.savedConfigs.count == 2)
        #expect(coordinator.savedConfigs.last?.unlockThreshold == -60)
    }

    @Test("Locking is held back during a drag and resumes only once the new limits are saved")
    func thresholdDragHoldsBackLocking() {
        let (vc, coordinator) = Self.makeExpandedPopover()
        func drag(_ slider: ThresholdSlider, to value: Int?) {
            slider.isDragging = true
            slider.onDragBegan?()
            if let value {
                slider.integerValue = value
                slider.sendAction(slider.action, to: slider.target)
            }
        }
        for slider in [vc.lockSlider, vc.unlockSlider] {
            coordinator.dragLog = []
            drag(slider, to: -70)
            #expect(coordinator.dragLog == ["begin"])
            slider.isDragging = false
            slider.onDragEnded?()
            #expect(coordinator.dragLog == ["begin", "save", "end"])
        }

        // A click that moves nothing has nothing to save, but must still end.
        coordinator.dragLog = []
        drag(vc.lockSlider, to: nil)
        vc.lockSlider.onDragEnded?()
        #expect(coordinator.dragLog == ["begin", "end"])

        // The popover can close with the mouse still down. Releasing it later saves nothing twice.
        coordinator.dragLog = []
        drag(vc.lockSlider, to: -80)
        vc.finishThresholdDrag()
        #expect(coordinator.dragLog == ["begin", "save", "end"])
        #expect(coordinator.savedConfigs.last?.lockThreshold == -80)
        vc.lockSlider.onDragEnded?()
        #expect(coordinator.dragLog == ["begin", "save", "end", "end"])
    }

    @Test("A failed password save shows that no password is left, before the alert appears")
    func failedPasswordSaveUpdatesPopover() {
        let (vc, coordinator) = Self.makeExpandedPopover()
        #expect(vc.pwChip.tone == .ready)
        #expect(vc.clearPasswordButton.isDescendant(of: vc.view))

        coordinator.passwordSaveError = CocoaError(.fileWriteUnknown)
        var alerts: [(title: String, chip: StatusChipButton.HealthTone, canClear: Bool)] = []
        vc.showErrorAlert = { title, _ in
            alerts.append((title, vc.pwChip.tone, vc.clearPasswordButton.isDescendant(of: vc.view)))
        }
        var bytes = Array("new password".utf8)
        vc.savePassword(utf8Bytes: &bytes)

        #expect(alerts.count == 1)
        #expect(alerts.first?.title == "Keychain Save Failed")
        #expect(alerts.first?.chip == .attention)
        #expect(alerts.first?.canClear == false)
    }

    /// Stands in for AppKit's own mouse tracking, which can't run inside the test process: it stops the
    /// main run loop, and the run then ends early while still reporting success.
    private final class TrackingStubCell: NSSliderCell {
        var onTrack: (() -> Void)?
        override func trackMouse(with event: NSEvent, in cellFrame: NSRect, of controlView: NSView, untilMouseUp flag: Bool) -> Bool {
            onTrack?()
            return true
        }
    }

    @Test("A limit slider reports a drag when the mouse goes down and once more when it is released")
    func thresholdSliderReportsDrag() throws {
        Self.ensureAppInitialized()
        let slider = ThresholdSlider(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        let cell = TrackingStubCell()
        slider.cell = cell
        var log: [String] = []
        cell.onTrack = { log.append("tracking, dragging: \(slider.isDragging)") }
        slider.onDragBegan = { log.append("began, dragging: \(slider.isDragging)") }
        slider.onDragEnded = { log.append("ended, dragging: \(slider.isDragging)") }

        slider.mouseDown(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 100, y: 10), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )))
        #expect(log == ["began, dragging: true", "tracking, dragging: true", "ended, dragging: false"])
    }

    @Test("Reports when Settings, and with it the iPhone picker, is shown or hidden")
    func reportsSettingsVisibility() {
        let (vc, _) = Self.makeExpandedPopover()
        var reported: [Bool] = []
        vc.onSettingsExpandedChanged = { reported.append($0) }
        vc.setSettingsExpanded(false)
        vc.setSettingsExpanded(true)
        #expect(reported == [false, true])
    }

    @Test("The automatic update switch shows and changes the setting, and a check without news says so")
    func autoUpdateSwitch() {
        let (vc, coordinator) = Self.makeExpandedPopover()
        #expect(vc.autoUpdateSwitch.state == .off)
        vc.autoUpdateSwitch.performClick(nil)
        #expect(coordinator.isAutoUpdateEnabled)
        vc.autoUpdateSwitch.performClick(nil)
        #expect(!coordinator.isAutoUpdateEnabled)

        coordinator.isAutoUpdateEnabled = true
        coordinator.updateState = .upToDate
        vc.render(snapshot: coordinator.snapshot)
        #expect(vc.autoUpdateSwitch.state == .on)
        #expect(vc.updateButton.title == "Up to Date")
        #expect(vc.unlockErrorLabel.isHidden)
    }

    @Test("Explains a saved password that did not unlock the Mac, but only while one is saved")
    func explainsRejectedPassword() {
        let snapshot = Self.makeSnapshot(state: .presentUnlocked, deviceID: UUID(), deviceName: "Test iPhone", rawRssi: -58, smoothedRssi: -58, typedPasswordDidNotUnlock: true)
        let coordinator = MockPopoverCoordinator(snapshot: snapshot, hasSavedPassword: true, isAccessibilityTrusted: true)
        let vc = PopoverViewController(coordinator: coordinator)
        _ = Self.layoutForTesting(vc)
        #expect(!vc.unlockErrorLabel.isHidden)
        #expect(vc.unlockErrorLabel.stringValue.contains("saved password"))
        Self.assertGeometryInvariants(for: vc, heightRange: 210...360, includeClearPassword: false)

        coordinator.hasSavedPassword = false
        vc.render(snapshot: snapshot)
        #expect(vc.unlockErrorLabel.isHidden)
    }

    @Test("Offscreen PNG snapshots render cleanly for compact + expanded in Aqua Light and Dark Aqua")
    func offscreenSnapshotsRenderAllFourVariants() throws {
        Self.ensureAppInitialized()
        let deviceID = UUID()
        let secondID = UUID()
        let devices = [
            DiscoveredBleDevice(id: deviceID, name: "My iPhone (iPhone17,2)", rssi: -58, isAppleDevice: true, isConnected: true, lastSeenAt: Date(), modelIdentifier: "iPhone17,2", isNamedDevice: true),
            DiscoveredBleDevice(id: secondID, name: "iPad Pro", rssi: -72, isAppleDevice: true, isConnected: false, lastSeenAt: Date(), isNamedDevice: true)
        ]
        let snapshot = Self.makeSnapshot(
            state: .presentUnlocked,
            deviceID: deviceID,
            deviceName: "My iPhone",
            rawRssi: -58,
            smoothedRssi: -58.2,
            bluetoothState: .poweredOn
        )
        let coordinator = MockPopoverCoordinator(
            snapshot: snapshot,
            discoveredDevices: devices,
            hasSavedPassword: true,
            isAccessibilityTrusted: true,
            isLaunchAtLoginEnabled: true
        )

        let outDir = ProcessInfo.processInfo.environment["PROXLOCK_SNAPSHOT_DIR"]

        let variants: [(fileName: String, expanded: Bool, appearance: NSAppearance.Name)] = [
            ("popover-compact-light.png", false, .aqua),
            ("popover-compact-dark.png", false, .darkAqua),
            ("popover-expanded-light.png", true, .aqua),
            ("popover-expanded-dark.png", true, .darkAqua)
        ]

        for variant in variants {
            let vc = PopoverViewController(coordinator: coordinator)
            _ = vc.view
            vc.setSettingsExpanded(variant.expanded, animatedResize: true)
            let (root, size) = Self.layoutForTesting(vc)

            let appearance = NSAppearance(named: variant.appearance)
            let container = SnapshotBackdropView(frame: NSRect(origin: .zero, size: size))
            container.appearance = appearance
            root.appearance = appearance
            root.frame = container.bounds
            container.addSubview(root)
            container.layoutSubtreeIfNeeded()

            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = appearance
            window.backgroundColor = .windowBackgroundColor
            window.contentView = container
            container.layoutSubtreeIfNeeded()

            guard let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds) else {
                Issue.record("Failed to allocate bitmapImageRep for \(variant.fileName)")
                continue
            }
            container.cacheDisplay(in: container.bounds, to: rep)

            let pngData = rep.representation(using: .png, properties: [:])
            #expect(pngData != nil && (pngData?.count ?? 0) > 2_000, "Expected non-trivial PNG data for \(variant.fileName)")

            if let outDir, !outDir.isEmpty, let pngData {
                let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
                try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                let fileURL = dirURL.appendingPathComponent(variant.fileName)
                try pngData.write(to: fileURL)
            }

            window.orderOut(nil)
        }
    }
}
