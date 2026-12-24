import AppKit
import Foundation
import Testing
@testable import ProxLockCore
@testable import ProxLockUI

@MainActor
@Suite("Popover layout")
struct PopoverLayoutTests {
    private nonisolated static let longName = "Test User's Extra Long iPhone 16 Pro Max Titanium Edition"

    /// Everything on screen that shows text or can be clicked, with its frame in the popover.
    private static func visibleElements(in root: NSView) -> [(view: NSView, frame: NSRect)] {
        var found: [(NSView, NSRect)] = []
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            if view is ProximityRangeBarView || view is NSScrollView || view is NSControl {
                let drawn = view.superview?.convert(view.alignmentRect(forFrame: view.frame), to: root) ?? view.frame
                found.append((view, drawn))
                return
            }
            view.subviews.forEach(visit)
        }
        root.subviews.forEach(visit)
        return found
    }

    private static func describe(_ view: NSView) -> String {
        let text = (view as? NSTextField)?.stringValue ?? (view as? NSButton)?.title ?? ""
        return "\(type(of: view)) '\(text)'"
    }

    private static func expectCleanLayout(_ popover: PopoverHarness, heights: ClosedRange<CGFloat>, _ label: String) {
        let size = popover.layout()
        let root = popover.vc.view
        #expect(size.width == 320)
        #expect(heights.contains(size.height), "\(label): height \(size.height)")

        let elements = visibleElements(in: root)
        for (view, frame) in elements {
            #expect(frame.width >= 8 && frame.height >= 12, "\(label): \(describe(view)) is \(frame.size)")
            #expect(root.bounds.insetBy(dx: 13, dy: 13).contains(frame), "\(label): \(describe(view)) at \(frame) leaves \(root.bounds)")
        }
        for (index, first) in elements.enumerated() {
            for second in elements[(index + 1)...] {
                let overlap = first.frame.intersection(second.frame)
                #expect(
                    overlap.width <= 0.5 || overlap.height <= 0.5,
                    "\(label): \(describe(first.view)) \(first.frame) overlaps \(describe(second.view)) \(second.frame)"
                )
            }
        }

        for (view, _) in elements {
            if let row = view as? SettingsValueRow {
                #expect(row.titleRect.width <= row.bounds.width - 60)
                #expect(row.valueRect.width >= 40 && !row.titleRect.intersects(row.valueRect), "\(label): \(describe(row))")
            }
            // A text field that wraps must be tall enough for its lines.
            if let field = view as? NSTextField, let cell = field.cell, cell.wraps {
                let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: field.bounds.width, height: 1_000)).height
                #expect(field.bounds.height >= needed - 1, "\(label): \(describe(field)) needs \(needed), has \(field.bounds.height)")
            }
        }
    }

    @Test("Compact popover in every range colour and while paused", arguments: ["iPhone 16 Pro", longName])
    func compact(name: String) {
        let states: [(String, ProxLockSnapshot)] = [
            ("green", .sample(phone: name, rssi: -56)),
            ("yellow", .sample(phone: name, rssi: -70)),
            ("red", .sample(.awayGrace(since: Date()), phone: name, rssi: -84)),
            ("locked", .sample(.lockedByProxLock, phone: name, rssi: -70)),
            ("by hand", .sample(.lockedManually, phone: name, awaitingDeparture: true)),
            ("no signal", .sample(.scanning, phone: name, rssi: nil)),
            ("paused", .sample(.paused(until: nil), phone: name)),
            ("paused 1h", .sample(.paused(until: Date().addingTimeInterval(3600)), phone: name))
        ]
        let popover = PopoverHarness()
        for (label, snapshot) in states {
            popover.render(snapshot)
            Self.expectCleanLayout(popover, heights: 160...245, label)
        }
        popover.render(.sample(rssi: -56))
        #expect(popover.vc.pauseControl.isHidden)
        #expect(popover.vc.banner.isHidden)
        #expect(popover.vc.settingsStack.isHidden)
    }

    @Test("Settings and the phone picker open without overlap and close to the same height")
    func settingsAndPicker() {
        let popover = PopoverHarness(.sample(phone: Self.longName)) {
            $0.discoveredDevices = (1...9).map { .sample("\(Self.longName) \($0)", rssi: -60 - $0) }
        }
        let compact = popover.layout()
        popover.vc.settingsButton.performClick(nil)
        Self.expectCleanLayout(popover, heights: 510...610, "settings")
        let settings = popover.layout()

        popover.vc.phoneRow.performClick(nil)
        Self.expectCleanLayout(popover, heights: 620...780, "picker")
        popover.vc.phoneRow.performClick(nil)
        #expect(popover.layout() == settings)

        popover.vc.delayRow.performClick(nil)
        Self.expectCleanLayout(popover, heights: 540...640, "delay")
        popover.vc.settingsButton.performClick(nil)
        #expect(popover.layout() == compact)
    }

    @Test("First run opens Settings on the list of iPhones and stays short enough for a small screen")
    func firstRun() {
        let popover = PopoverHarness(.sample(.unconfigured, phone: nil, rssi: nil, bluetooth: .unauthorized)) {
            $0.hasSavedPassword = false
            $0.isAccessibilityTrusted = false
        }
        #expect(popover.vc.isSettingsExpanded)
        #expect(popover.vc.isPhonePickerOpen)
        #expect(!popover.vc.phonePicker.emptyLabel.isHidden)
        #expect(!popover.vc.pauseButton.isEnabled)
        Self.expectCleanLayout(popover, heights: 600...790, "first run")
    }

    @Test("Schedule, suggestion and Undo fit in every combination", arguments: [false, true], [false, true])
    func scheduleAndSuggestion(hasSchedule: Bool, isSettingsOpen: Bool) {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let snapshot = ProxLockSnapshot.sample(phone: Self.longName, rssi: -48)
            let popover = PopoverHarness(hasSchedule ? snapshot.scheduled() : snapshot, appearance: appearance, now: .monday(12)) {
                $0.learnedSignal = .desk
                $0.discoveredDevices = (1...9).map { .sample("\(Self.longName) \($0)", rssi: -60 - $0) }
            }
            popover.vc.setSettingsExpanded(isSettingsOpen)
            let bar = popover.vc.suggestionBar
            for title in ["Use", "Undo"] {
                #expect(bar.actionButton.title == title)
                Self.expectCleanLayout(popover, heights: 210...740, title)
                for label in [bar.titleLabel, bar.subtitleLabel] where !label.isHidden {
                    #expect(label.bounds.width >= label.intrinsicContentSize.width - 0.5, "\(label.stringValue) is cut off")
                }
                if title == "Use" { bar.actionButton.performClick(nil) }
            }
            if isSettingsOpen {
                popover.vc.setPhonePickerOpen(true)
                Self.expectCleanLayout(popover, heights: 620...820, "picker")
            }
            popover.coordinator.isAccessibilityTrusted = false
            let config = popover.coordinator.snapshot.config
            popover.render(popover.coordinator.snapshot.with(state: .paused(until: nil), config: config))
            Self.expectCleanLayout(popover, heights: 210...860, "paused with a message")
        }
    }

    @Test("The footer has room for every update state")
    func footer() {
        let release = ProxLockReleaseManifest(
            version: "10.20.30", build: 5, minMacOS: "14.0", arch: "arm64",
            sha256: String(repeating: "a", count: 64), sizeBytes: 2_000_000,
            downloadUrl: "https://github.com/jn04dev/proxlock/releases/download/proxlock-v0.1.4/ProxLock-v0.1.4-arm64.zip"
        )
        let popover = PopoverHarness()
        popover.coordinator.updateState = .available(release)
        popover.render()
        #expect(popover.vc.settingsButton.showsBadge) // the footer is out of sight
        popover.vc.setSettingsExpanded(true)
        #expect(!popover.vc.settingsButton.showsBadge)

        let titles: [(ProxLockUpdateState, String)] = [
            (.idle, "Check for updates"), (.checking, "Checking\u{2026}"), (.upToDate, "Up to date"),
            (.available(release), "Install 10.20.30"), (.downloading(release, progress: 1), "Downloading 100%"),
            (.verifying(release), "Verifying\u{2026}"), (.installing(release), "Restarting\u{2026}"), (.failed("Offline."), "Retry update")
        ]
        for (state, title) in titles {
            popover.coordinator.updateState = state
            popover.render()
            #expect(popover.vc.updateButton.title == title)
            Self.expectCleanLayout(popover, heights: 510...710, title)
        }
    }

    /// Set PROXLOCK_SNAPSHOT_DIR to also save the images.
    @Test("Draws in Light and Dark Mode")
    func snapshots() throws {
        let phoneID = UUID()
        func settings(_ popover: PopoverHarness) { popover.vc.setSettingsExpanded(true) }
        func picker(_ popover: PopoverHarness) {
            settings(popover)
            popover.vc.setPhonePickerOpen(true)
        }
        let states: [(name: String, snapshot: ProxLockSnapshot, setUp: (PopoverHarness) -> Void)] = [
            ("green", .sample(rssi: -56), { _ in }),
            ("yellow", .sample(rssi: -70), { _ in }),
            ("red", .sample(.lockedByProxLock, rssi: -84), { _ in }),
            ("locking", .sample(.awayGrace(since: Date()), rssi: -78), { _ in }),
            ("paused", .sample(.paused(until: nil), rssi: -56), { _ in }),
            ("attention", .sample(rssi: -58), {
                $0.coordinator.isAccessibilityTrusted = false
            }),
            ("attention-long", .sample(rssi: -58), {
                $0.coordinator.lastStatusWarning = ProxLockWarning(
                    "The screen saver started but your Mac did not lock. In System Settings > Lock Screen, require a password immediately after the screen saver begins.",
                    remedy: .openLockScreenSettings
                )
                $0.coordinator.isAccessibilityTrusted = false
                $0.coordinator.hasSavedPassword = false
            }),
            ("attention-error", .sample(.scanning, rssi: nil, bluetooth: .poweredOff), { _ in }),
            ("settings", .sample(rssi: -56), settings),
            ("picker", .sample(rssi: -56, phoneID: phoneID), {
                $0.coordinator.discoveredDevices = [
                    .sample("iPhone 16 Pro", id: phoneID, rssi: -52, isBonded: true), .sample("Office iPhone", rssi: -71)
                ]
                picker($0)
            }),
            ("schedule", .sample(rssi: -58).scheduled(), { _ in }),
            ("schedule-other", .sample(rssi: -58).scheduled(), {
                $0.vc.scheduleControls.onSelectWindow?(.normal)
            }),
            ("suggested", .sample(rssi: -48), { $0.coordinator.learnedSignal = .desk }),
            ("undo", .sample(rssi: -48), {
                $0.coordinator.learnedSignal = .desk
                $0.render()
                $0.vc.suggestionBar.actionButton.performClick(nil)
            }),
            ("settings-v021", .sample(rssi: -58).scheduled(), {
                $0.coordinator.learnedSignal = .desk
                $0.coordinator.dismissedSuggestion = RangeSuggestion(suggestedLock: -66, suggestedUnlock: -60)
                settings($0)
            }),
            ("first-run", .sample(.unconfigured, phone: nil, rssi: nil), {
                $0.coordinator.isAccessibilityTrusted = false
                $0.coordinator.hasSavedPassword = false
            })
        ]
        let folder = ProcessInfo.processInfo.environment["PROXLOCK_SNAPSHOT_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var images: Set<Data> = []
        for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (name, snapshot, setUp) in states {
                let popover = PopoverHarness(snapshot, appearance: appearance, now: .monday(12))
                setUp(popover)
                popover.render()
                let png = try popover.png()
                #expect(images.insert(png).inserted, "\(mode)-\(name) looks like another state")
                if let folder {
                    try png.write(to: folder.appendingPathComponent("\(mode)-\(name).png"))
                }
            }
        }
    }
}
