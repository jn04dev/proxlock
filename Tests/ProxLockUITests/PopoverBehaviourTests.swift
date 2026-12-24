import AppKit
import Foundation
import Testing
@testable import ProxLockCore
@testable import ProxLockUI

@MainActor
@Suite("Range bar")
struct RangeBarTests {
    private static func limits(_ popover: PopoverHarness) -> [Int] {
        [popover.vc.rangeBar.lockThreshold, popover.vc.rangeBar.unlockThreshold]
    }

    @Test("Dragging Lock past Unlock and back moves only Lock, and saves once on release")
    func overshootAndBack() throws {
        let popover = PopoverHarness()
        popover.coordinator.log = []
        let drag = try popover.press(.lock)
        try drag(17)
        #expect(Self.limits(popover) == [-58, -53])
        #expect(popover.vc.unlockValueLabel.stringValue == "\u{2212}53 dBm")
        #expect(popover.vc.gapValueLabel.stringValue == "5 dB")

        // The refresh every second must not pull the handles back while the mouse is down.
        popover.vc.render(snapshot: popover.coordinator.snapshot)
        #expect(Self.limits(popover) == [-58, -53])
        #expect(popover.coordinator.log == ["begin"])

        try drag(2)
        #expect(Self.limits(popover) == [-73, -65])
        try popover.release(.lock)
        #expect(popover.coordinator.log == ["begin", "save", "end"])
        #expect(popover.coordinator.savedConfigs.map(\.lockThreshold) == [-73])
        #expect(popover.coordinator.savedConfigs.map(\.unlockThreshold) == [-65])
        #expect(Self.limits(popover) == [-73, -65])
    }

    @Test("Dragging Unlock past Lock and back moves only Unlock")
    func unlockOvershootAndBack() throws {
        let popover = PopoverHarness()
        let drag = try popover.press(.unlock)
        try drag(-20)
        #expect(Self.limits(popover) == [-90, -85])
        try drag(5)
        #expect(Self.limits(popover) == [-75, -60])
        try popover.release(.unlock)
        #expect(popover.coordinator.savedConfigs.count == 1)
        #expect(popover.coordinator.savedConfigs.last?.lockThreshold == -75)
    }

    @Test("Dragging the gap moves both limits, keeps their distance and stops at the ends")
    func gapDrag() throws {
        let popover = PopoverHarness()
        let drag = try popover.press(.gap)
        try drag(4)
        #expect(Self.limits(popover) == [-71, -61])
        try drag(60)
        #expect(Self.limits(popover) == [-50, -40])
        try drag(-60)
        #expect(Self.limits(popover) == [-95, -85])
        try popover.release(.gap)
        #expect(popover.coordinator.savedConfigs.count == 1)
        #expect(popover.coordinator.savedConfigs.last?.unlockThreshold == -85)
    }

    @Test("A click, or a drag back to the start, saves nothing but still lets the Mac lock again")
    func nothingToSave() throws {
        let popover = PopoverHarness()
        popover.coordinator.log = []
        _ = try popover.press(.lock)
        try popover.release(.lock)
        #expect(popover.coordinator.log == ["begin", "end"])

        let drag = try popover.press(.gap)
        try drag(8)
        try drag(0)
        try popover.release(.gap)
        #expect(popover.coordinator.log == ["begin", "end", "begin", "end"])
    }

    @Test("Closing the popover mid-drag saves, lets the Mac lock again and ignores the rest of the drag",
          arguments: ProximityRangeBarView.Part.allCases)
    func closingMidDrag(part: ProximityRangeBarView.Part) throws {
        let popover = PopoverHarness()
        popover.coordinator.log = []
        let drag = try popover.press(part)
        try drag(-3)
        popover.vc.popoverDidClose()
        #expect(popover.coordinator.log == ["begin", "save", "end"])
        let saved = Self.limits(popover)
        try drag(10)
        try popover.release(part)
        #expect(popover.coordinator.log == ["begin", "save", "end"])
        #expect(Self.limits(popover) == saved)
    }

    @Test("While dragging, colours follow the previewed limits and no countdown runs")
    func dragPreviewsColours() throws {
        let popover = PopoverHarness(.sample(rssi: -70))
        #expect(popover.vc.statusDot.zone == .yellow)
        let drag = try popover.press(.lock)
        try drag(7)
        #expect(popover.vc.statusDot.zone == .red)
        #expect(popover.vc.rangeBar.zone == .red)
        // The Mac doesn't lock during a drag, so a countdown would be wrong.
        popover.coordinator.snapshot = popover.coordinator.snapshot.with(
            state: .awayGrace(since: Date()), config: popover.coordinator.snapshot.config
        )
        popover.vc.render(snapshot: popover.coordinator.snapshot)
        #expect(popover.vc.headlineLabel.stringValue == "Out of range")
        #expect(popover.vc.detailLabel.stringValue == "iPhone 16 Pro")
    }

    @Test("Each handle is grabbed where it is drawn, even when both are as close as they can be")
    func hitAreas() throws {
        for snapshot in [ProxLockSnapshot.sample(), .sample(lock: -70, unlock: -65), .sample(lock: -95, unlock: -40)] {
            let popover = PopoverHarness(snapshot)
            let bar = popover.vc.rangeBar
            let content = try #require(popover.window.contentView)
            #expect(content.hitTest(popover.center(of: .lock)) === bar.lockHandle)
            #expect(content.hitTest(popover.center(of: .unlock)) === bar.unlockHandle)
            let above = bar.gapHandle.convert(NSPoint(x: bar.gapHandle.bounds.midX, y: 40), to: nil)
            #expect(content.hitTest(above) === bar.gapHandle)
        }
    }

    @Test("The signal label stays inside the bar at both ends")
    func pillStaysInside() throws {
        let popover = PopoverHarness()
        let bar = popover.vc.rangeBar
        for rssi in [-120.0, -100, -99, -58, -36, -35, -10] {
            popover.render(.sample(rssi: rssi))
            let pill = bar.pillRect(for: try #require(bar.signalText))
            #expect(pill.minX >= 0 && pill.maxX <= bar.bounds.maxX, "\(rssi): \(pill)")
            #expect(pill.minY >= 0 && pill.maxY <= bar.bounds.maxY)
        }
        popover.render(.sample(.scanning, rssi: nil))
        #expect(bar.signalText == nil)
    }

    @Test("Arrow keys and VoiceOver move a part by 1 dBm and save at once")
    func keyboardAndVoiceOver() throws {
        let popover = PopoverHarness()
        let bar = popover.vc.rangeBar
        func press(_ key: NSEvent.SpecialKey, on part: ProximityRangeBarView.Part) throws {
            let characters = String(Character(key.unicodeScalar))
            bar.handle(for: part).keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: popover.window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
            )))
        }
        try press(.leftArrow, on: .lock)
        #expect(Self.limits(popover) == [-76, -65])
        try press(.upArrow, on: .lock)
        #expect(Self.limits(popover) == [-75, -65])
        try press(.rightArrow, on: .unlock)
        #expect(Self.limits(popover) == [-75, -64])
        try press(.downArrow, on: .gap)
        #expect(Self.limits(popover) == [-76, -65])
        #expect(popover.coordinator.savedConfigs.count == 4)

        #expect(bar.gapHandle.accessibilityPerformIncrement())
        #expect(bar.lockHandle.accessibilityPerformDecrement())
        #expect(Self.limits(popover) == [-76, -64])
        #expect(popover.coordinator.savedConfigs.count == 6)
    }

    @Test("VoiceOver reads a name, a value and the range of every part")
    func accessibility() {
        let popover = PopoverHarness()
        let bar = popover.vc.rangeBar
        #expect(bar.accessibilityLabel() == "iPhone signal: \u{2212}58 dBm, in range")
        #expect(bar.lockHandle.accessibilityLabel() == "Lock below")
        #expect(bar.lockHandle.accessibilityValueDescription() == "\u{2212}75 dBm")
        #expect(bar.lockHandle.accessibilityMinValue() as? Int == -95)
        #expect(bar.lockHandle.accessibilityMaxValue() as? Int == -50)
        #expect(bar.unlockHandle.accessibilityLabel() == "Unlock above")
        #expect(bar.unlockHandle.accessibilityValue() as? Int == -65)
        #expect(bar.gapHandle.accessibilityValueDescription() == "10 dB, from \u{2212}75 dBm to \u{2212}65 dBm")
        for part in ProximityRangeBarView.Part.allCases {
            #expect(bar.handle(for: part).accessibilityRole() == .slider)
            #expect(bar.handle(for: part).acceptsFirstResponder)
        }
        #expect(popover.vc.pauseButton.accessibilityLabel() == "Pause")
        #expect(popover.vc.settingsButton.accessibilityLabel() == "Settings")
        #expect(popover.vc.activityGuardSwitch.accessibilityLabel() == "Stay unlocked while I\u{2019}m typing")
    }
}

@MainActor
@Suite("Attention banner")
struct AttentionBannerTests {
    private struct Case {
        let message: String
        let button: String?
        let request: String?
        var snapshot = ProxLockSnapshot.sample()
        var setUp: (MockPopoverCoordinator) -> Void = { _ in }
    }

    private static let cases: [Case] = [
        Case(message: "allow Bluetooth", button: "Allow", request: "open Bluetooth privacy",
             snapshot: .sample(.scanning, rssi: nil, bluetooth: .unauthorized)),
        Case(message: "needs Bluetooth", button: "Open Bluetooth", request: "open Bluetooth",
             snapshot: .sample(.scanning, rssi: nil, bluetooth: .poweredOff)),
        Case(message: "support the Bluetooth", button: nil, request: nil,
             snapshot: .sample(.scanning, rssi: nil, bluetooth: .unsupported)),
        Case(message: "after 2 failed attempts", button: "Update Password", request: "password",
             snapshot: .sample(.lockedByProxLock, failures: 2)),
        Case(message: "did not lock", button: "Open Lock Screen", request: "open Lock Screen",
             setUp: { $0.lastStatusWarning = ProxLockWarning("The screen saver started but your Mac did not lock.", remedy: .openLockScreenSettings) }),
        Case(message: "could not unlock", button: "Allow", request: "open Accessibility",
             setUp: {
                 $0.isAccessibilityTrusted = false
                 $0.lastStatusWarning = ProxLockWarning("ProxLock could not unlock your Mac.", remedy: .allowAccessibility)
             }),
        Case(message: "No login password", button: "Set Password", request: "password",
             setUp: {
                 $0.hasSavedPassword = false
                 $0.lastStatusWarning = ProxLockWarning("No login password is saved in Keychain.", remedy: .updatePassword)
             }),
        Case(message: "another app", button: nil, request: nil,
             setUp: { $0.lastStatusWarning = ProxLockWarning("The saved Keychain item belongs to another app.") }),
        Case(message: "stayed locked", button: "Update Password", request: "password",
             snapshot: .sample(typedPasswordDidNotUnlock: true)),
        Case(message: "allow Accessibility", button: "Allow", request: "open Accessibility",
             setUp: { $0.isAccessibilityTrusted = false }),
        Case(message: "save your login password", button: "Set Password", request: "password",
             setUp: { $0.hasSavedPassword = false }),
        Case(message: "ID is temporary", button: "Open Bluetooth", request: "open Bluetooth",
             setUp: { $0.pairingState = .unpaired }),
        Case(message: "Keep your iPhone nearby", button: "Open Bluetooth", request: "open Bluetooth",
             setUp: { $0.pairingState = .unverified("Keep your iPhone nearby to verify Bluetooth pairing.") }),
        Case(message: "The download was interrupted", button: "Try Again", request: "update",
             setUp: { $0.updateState = .failed("The download was interrupted.") })
    ]

    @Test("Every warning has a message, and its button does what it says")
    func everyWarning() throws {
        for item in Self.cases {
            let popover = PopoverHarness(item.snapshot, configure: item.setUp)
            popover.vc.showPasswordPrompt = { popover.coordinator.log.append("password") }
            let banner = popover.vc.banner
            #expect(!banner.isHidden, "\(item.message)")
            #expect(banner.messageLabel.stringValue.contains(item.message))
            #expect(banner.pagerButton.isHidden, "\(item.message) is reported twice")
            #expect(banner.actionButton.isHidden == (item.button == nil))
            #expect(banner.bounds.contains(banner.messageLabel.frame))
            if let button = item.button {
                #expect(banner.actionButton.title == button)
                #expect(banner.bounds.contains(banner.actionButton.frame))
                #expect(!banner.messageLabel.frame.intersects(banner.actionButton.frame), "\(item.message)")
            }
            popover.coordinator.log = []
            banner.actionButton.performClick(nil)
            #expect(popover.coordinator.log == (item.request.map { [$0] } ?? []))

            // Once fixed, the popover goes back to its compact height.
            let fixed = PopoverHarness()
            popover.coordinator.lastStatusWarning = nil
            popover.coordinator.isAccessibilityTrusted = true
            popover.coordinator.hasSavedPassword = true
            popover.coordinator.pairingState = .paired
            popover.coordinator.updateState = .idle
            #expect(popover.layout().height > fixed.layout().height + 30)
            popover.render(.sample())
            #expect(banner.isHidden)
            #expect(popover.layout() == fixed.layout())
        }
    }

    @Test("Nothing to fix shows no banner, and a running pairing check is not a problem")
    func quiet() {
        #expect(PopoverHarness().vc.banner.isHidden)
        let checking = PopoverHarness { $0.pairingState = .checking }
        #expect(checking.vc.banner.isHidden)
        checking.vc.setSettingsExpanded(true)
        checking.vc.setPhonePickerOpen(true)
        #expect(checking.vc.phonePicker.statusLabel.stringValue.contains("pairing"))
        checking.render(.sample(.scanning, rssi: nil, bluetooth: .unauthorized))
        #expect(checking.vc.phonePicker.statusLabel.stringValue == "Bluetooth not allowed")
        // A saved password that didn't work is no problem once it is gone. The missing one is.
        let removed = PopoverHarness(.sample(typedPasswordDidNotUnlock: true)) { $0.hasSavedPassword = false }
        #expect(removed.vc.banner.currentItem?.kind == .passwordMissing)
    }

    @Test("Several problems are paged through, and a more important one comes to the front")
    func paging() {
        let popover = PopoverHarness {
            $0.isAccessibilityTrusted = false
            $0.hasSavedPassword = false
            $0.updateState = .failed("Offline.")
        }
        let banner = popover.vc.banner
        #expect(banner.pagerButton.title == "1 of 3 \u{203A}")
        var seen = [banner.currentItem?.kind]
        for _ in 0..<2 {
            banner.pagerButton.performClick(nil)
            popover.layout()
            #expect(!banner.messageLabel.frame.intersects(banner.pagerButton.frame))
            #expect(!banner.actionButton.frame.intersects(banner.pagerButton.frame))
            seen.append(banner.currentItem?.kind)
        }
        #expect(seen == [.accessibility, .passwordMissing, .updateFailed])

        popover.render() // the next refresh doesn't turn the page back
        #expect(banner.currentItem?.kind == .updateFailed)
        popover.render(.sample(.scanning, rssi: nil, bluetooth: .poweredOff))
        #expect(banner.currentItem?.kind == .bluetoothOff)
        banner.pagerButton.performClick(nil)
        #expect(banner.currentItem?.kind == .accessibility)
    }
}

@MainActor
@Suite("Popover settings")
struct PopoverSettingsTests {
    @Test("Looks for iPhones only while the picker is on screen")
    func scansOnlyWithPicker() {
        let popover = PopoverHarness()
        let vc = popover.vc
        #expect(popover.coordinator.log.isEmpty)
        vc.settingsButton.performClick(nil)
        #expect(popover.coordinator.log.isEmpty)
        vc.phoneRow.performClick(nil)
        #expect(popover.coordinator.log == ["picker true"])
        vc.phoneRow.performClick(nil)
        #expect(popover.coordinator.log == ["picker true", "picker false"])

        vc.phoneRow.performClick(nil)
        vc.settingsButton.performClick(nil)
        #expect(popover.coordinator.log.suffix(2) == ["picker true", "picker false"])
        vc.settingsButton.performClick(nil)
        #expect(!vc.isPhonePickerOpen)

        vc.phoneRow.performClick(nil)
        popover.coordinator.log = []
        vc.popoverDidClose()
        #expect(popover.coordinator.log.contains("picker false"))
        popover.coordinator.log = []
        vc.popoverWillOpen()
        #expect(vc.isSettingsExpanded)
        #expect(popover.coordinator.log.isEmpty)
    }

    @Test("On first run it looks for iPhones as soon as the popover opens, not before")
    func firstRunScan() {
        _ = NSApplication.shared
        let coordinator = MockPopoverCoordinator(snapshot: .sample(.unconfigured, phone: nil, rssi: nil))
        let vc = PopoverViewController(coordinator: coordinator)
        _ = vc.view
        #expect(coordinator.log.isEmpty)
        vc.popoverWillOpen()
        #expect(coordinator.log == ["picker true"])

        coordinator.discoveredDevices = [.sample("New iPhone")]
        vc.render(snapshot: coordinator.snapshot)
        vc.phonePicker.rows.first?.performClick(nil)
        #expect(coordinator.log == ["picker true", "select New iPhone", "picker false"])
        #expect(vc.phoneRow.value == "New iPhone")
        #expect(vc.isSettingsExpanded)
    }

    @Test("Refresh and Forget are in the picker")
    func refreshAndForget() {
        let popover = PopoverHarness()
        popover.vc.setSettingsExpanded(true)
        popover.vc.setPhonePickerOpen(true)
        popover.coordinator.log = []
        popover.vc.phonePicker.refreshButton.performClick(nil)
        popover.vc.phonePicker.forgetButton.performClick(nil)
        #expect(popover.coordinator.log == ["refresh", "forget"])
        #expect(popover.vc.phoneRow.value == "Choose iPhone")
        #expect(!popover.vc.phonePicker.forgetButton.isEnabled)
        #expect(popover.vc.phonePicker.rows.isEmpty)
    }

    @Test("Rows in the picker keep their device and place while the list changes")
    func stableRows() throws {
        let selected = UUID(), second = UUID(), third = UUID()
        let popover = PopoverHarness(.sample(phone: nil)) {
            $0.snapshot = $0.snapshot.with(config: ProxLockConfig(selectedDeviceID: selected, selectedDeviceName: "Mine"))
            $0.discoveredDevices = [.sample("B", id: second), .sample("Mine", id: selected)]
        }
        popover.vc.setSettingsExpanded(true)
        popover.vc.setPhonePickerOpen(true)
        let picker = popover.vc.phonePicker
        #expect(picker.rows.map(\.entry.name) == ["Mine", "B"])
        #expect(picker.rows.map(\.entry.isSelected) == [true, false])
        let row = try #require(picker.rows.last)

        popover.coordinator.discoveredDevices = [.sample("C", id: third, rssi: -40), .sample("B", id: second, rssi: -90)]
        popover.render()
        #expect(picker.rows.map(\.entry.name) == ["Mine", "B", "C"])
        #expect(picker.rows[1] === row)
        #expect(row.entry.detail.contains("\u{2212}90 dBm"))
        #expect(picker.rows[0].entry.detail == "Not nearby")

        // Two iPhones can have the same name. Each row still picks its own.
        popover.coordinator.discoveredDevices = [.sample("B", id: third), .sample("B", id: second)]
        popover.render()
        #expect(picker.rows.map(\.entry.id) == [selected, second, third])
        row.performClick(nil)
        #expect(popover.coordinator.snapshot.config.selectedDeviceID == second)
    }

    @Test("Pause stops until resumed, can be limited to an hour, and resumes")
    func pause() throws {
        let popover = PopoverHarness()
        popover.vc.pauseButton.performClick(nil)
        #expect(popover.coordinator.pauses.last?.active == false)
        #expect(popover.coordinator.pauses.last?.until == nil)

        popover.render(.sample(.paused(until: nil)))
        #expect(!popover.vc.pauseControl.isHidden)
        #expect(popover.vc.pauseControl.selectedSegment == 1)
        #expect(popover.vc.pauseButton.accessibilityLabel() == "Resume")
        #expect((0.45...0.5).contains(popover.vc.rangeBar.alphaValue))

        popover.vc.pauseControl.selectedSegment = 0
        popover.vc.pauseControl.sendAction(popover.vc.pauseControl.action, to: popover.vc.pauseControl.target)
        let until = try #require(popover.coordinator.pauses.last?.until)
        #expect(abs(until.timeIntervalSinceNow - 3600) < 5)

        popover.vc.pauseButton.performClick(nil)
        #expect(popover.coordinator.pauses.last?.active == true)
    }

    @Test("Waiting time covers 1 to 30 seconds")
    func delay() {
        let popover = PopoverHarness()
        let vc = popover.vc
        vc.setSettingsExpanded(true)
        #expect(vc.delayRow.value == "3 seconds")
        vc.delayRow.performClick(nil)
        #expect(vc.isDelaySliderOpen)
        for (value, text) in [(1, "1 second"), (30, "30 seconds"), (17, "17 seconds")] {
            vc.delaySlider.integerValue = value
            vc.delaySlider.sendAction(vc.delaySlider.action, to: vc.delaySlider.target)
            #expect(vc.delayRow.value == text)
            #expect(popover.coordinator.savedConfigs.last?.lockDelaySeconds == TimeInterval(value))
        }
        #expect(vc.delaySlider.minValue == 1)
        #expect(vc.delaySlider.maxValue == 30)
    }

    @Test("When I leave is chosen from a menu")
    func walkAwayAction() throws {
        let popover = PopoverHarness()
        var shown: NSMenu?
        popover.vc.showMenu = { menu, _ in shown = menu }
        #expect(popover.vc.leaveRow.value == "Lock and sleep")
        popover.vc.leaveRow.performClick(nil)
        let menu = try #require(shown)
        #expect(menu.items.map(\.title) == ["Lock and sleep", "Screen saver"])
        #expect(menu.items.map(\.state) == [.on, .off])
        menu.performActionForItem(at: 1)
        #expect(popover.coordinator.savedConfigs.last?.walkAwayAction == .screensaver)
        #expect(popover.vc.leaveRow.value == "Screen saver")
    }

    @Test("The password can be set, changed and removed")
    func password() throws {
        let popover = PopoverHarness { $0.hasSavedPassword = false }
        var prompts = 0
        var shown: NSMenu?
        popover.vc.showPasswordPrompt = { prompts += 1 }
        popover.vc.showMenu = { menu, _ in shown = menu }
        #expect(popover.vc.passwordRow.value == "Not set")
        popover.vc.passwordRow.performClick(nil)
        #expect(prompts == 1)

        var bytes = Array("secret".utf8)
        popover.vc.savePassword(utf8Bytes: &bytes)
        #expect(popover.vc.passwordRow.value == "Saved")
        popover.vc.passwordRow.performClick(nil)
        let menu = try #require(shown)
        menu.performActionForItem(at: 0)
        #expect(prompts == 2)
        menu.performActionForItem(at: 1)
        #expect(popover.vc.passwordRow.value == "Not set")
        #expect(popover.vc.banner.currentItem?.kind == .passwordMissing)
    }

    @Test("A failed password save shows that no password is left, before the alert appears")
    func failedPasswordSave() {
        let popover = PopoverHarness { $0.passwordSaveError = CocoaError(.fileWriteUnknown) }
        var alerts: [[String]] = []
        popover.vc.showErrorAlert = { title, _ in alerts.append([title, popover.vc.passwordRow.value]) }
        var bytes = Array("new password".utf8)
        popover.vc.savePassword(utf8Bytes: &bytes)
        #expect(alerts == [["Keychain Save Failed", "Not set"]])
    }

    @Test("Switches show and change their settings, and a failure turns Open at login back")
    func switches() {
        let popover = PopoverHarness()
        let vc = popover.vc
        vc.setSettingsExpanded(true)
        #expect(vc.activityGuardSwitch.state == .on)
        vc.activityGuardSwitch.performClick(nil)
        #expect(popover.coordinator.savedConfigs.last?.activityGuardEnabled == false)
        vc.manualGuardSwitch.performClick(nil)
        #expect(popover.coordinator.savedConfigs.last?.manualLockGuardEnabled == false)
        #expect(vc.autoUpdateSwitch.state == .off)
        vc.autoUpdateSwitch.performClick(nil)
        #expect(popover.coordinator.isAutoUpdateEnabled)

        popover.coordinator.launchAtLoginError = CocoaError(.featureUnsupported)
        var alerts = 0
        vc.showErrorAlert = { _, _ in alerts += 1 }
        vc.launchAtLoginSwitch.performClick(nil)
        #expect(alerts == 1)
        #expect(vc.launchAtLoginSwitch.state == .on)
    }

    @Test("The footer shows the version and starts an update check")
    func footer() {
        let popover = PopoverHarness()
        popover.vc.setSettingsExpanded(true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        #expect(popover.vc.versionLabel.stringValue == version ?? "0.2.1")
        popover.vc.updateButton.performClick(nil)
        #expect(popover.coordinator.log == ["update"])
    }
}
