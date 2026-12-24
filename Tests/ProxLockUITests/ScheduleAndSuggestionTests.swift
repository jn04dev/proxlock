import AppKit
import Foundation
import Testing
@testable import ProxLockCore
@testable import ProxLockUI

extension Date {
    /// A Monday, in this Mac's time zone.
    static func monday(_ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: hour, minute: minute))!
    }
}

extension ProxLockSnapshot {
    /// Work hours lock below -84 and unlock above -72. Other times keep their own limits.
    func scheduled() -> ProxLockSnapshot {
        var config = config
        config.setScheduleEnabled(true)
        config.setLimits(ProxLockLimits(lock: -84, unlock: -72), in: .scheduled)
        return with(config: config)
    }
}

extension LearnedSignal {
    /// Leads to -66 and -60 for the standard limits.
    static let desk = LearnedSignal(
        counts: Dictionary(uniqueKeysWithValues: (-60 ... -40).map { dbm in
            (dbm, Int(640 * exp(-pow(Double(dbm + 50), 2) / 40)))
        }),
        activeSeconds: 4 * 60 * 60
    )
}

@MainActor
private func limits(_ popover: PopoverHarness) -> [Int] {
    [popover.vc.rangeBar.lockThreshold, popover.vc.rangeBar.unlockThreshold]
}

@MainActor
private func choose(_ window: LimitsWindow, in popover: PopoverHarness) {
    let control = popover.vc.scheduleControls.windowControl
    control.selectedSegment = window == .scheduled ? 0 : 1
    control.sendAction(control.action, to: control.target)
}

@MainActor
@Suite("Schedule in the popover")
struct SchedulePopoverTests {
    @Test("Hidden until it is switched on, and switching it on changes no limit")
    func switchedOn() {
        let popover = PopoverHarness(now: .monday(12))
        #expect(popover.vc.scheduleControls.isHidden)
        popover.vc.setSettingsExpanded(true)
        let before = popover.layout().height
        popover.vc.scheduleSwitch.performClick(nil)
        #expect(popover.coordinator.snapshot.config.scheduleEnabled)
        #expect(!popover.vc.scheduleControls.isHidden)
        #expect(popover.vc.preferredContentSize.height > before + 50)
        #expect(limits(popover) == [-75, -65])
        #expect(popover.vc.scheduleControls.windowControl.selectedSegment == 0)
        popover.vc.scheduleSwitch.performClick(nil)
        #expect(popover.layout().height == before)
    }

    @Test("Shows the limits that apply now, and follows the clock until someone chooses")
    func followsClock() {
        let popover = PopoverHarness(.sample(rssi: -70).scheduled(), now: .monday(17, 29))
        #expect(limits(popover) == [-84, -72])
        #expect(popover.vc.statusDot.zone == .green)
        popover.vc.now = { .monday(17, 30) }
        popover.render()
        #expect(limits(popover) == [-75, -65])
        #expect(popover.vc.scheduleControls.windowControl.selectedSegment == 1)
        #expect(popover.vc.statusDot.zone == .yellow)

        choose(.scheduled, in: popover)
        popover.render()
        #expect(limits(popover) == [-84, -72])
        popover.vc.setSettingsExpanded(true)
        popover.vc.setPhonePickerOpen(true) // hides the schedule, so the bar shows what applies
        #expect(popover.vc.scheduleControls.isHidden)
        #expect(limits(popover) == [-75, -65])
        popover.vc.setPhonePickerOpen(false)
        #expect(limits(popover) == [-84, -72])
        popover.vc.popoverDidClose()
        popover.vc.popoverWillOpen()
        #expect(limits(popover) == [-75, -65])
    }

    @Test("The headline follows the limits that apply, not the ones being looked at")
    func headlineStaysLive() {
        let popover = PopoverHarness(.sample(rssi: -70).scheduled(), now: .monday(12))
        #expect(popover.vc.rangeBar.zone == .green)
        choose(.normal, in: popover)
        #expect(popover.vc.headlineLabel.stringValue == "In range")
        #expect(popover.vc.statusDot.zone == .green)
        #expect(popover.vc.rangeBar.zone == .neutral)
        #expect(popover.vc.unlockValueLabel.stringValue == "\u{2212}65 dBm")
    }

    @Test("A drag previews and saves only the limits on screen", arguments: LimitsWindow.allCases)
    func dragTarget(window: LimitsWindow) throws {
        let popover = PopoverHarness(.sample(rssi: -70).scheduled(), now: .monday(12))
        choose(window, in: popover)
        let other: LimitsWindow = window == .normal ? .scheduled : .normal
        let before = popover.coordinator.snapshot.config
        popover.coordinator.log = []
        let drag = try popover.press(.gap)
        try drag(4)
        popover.vc.chosenWindow = nil
        popover.vc.now = { .monday(window == .scheduled ? 20 : 12) } // the other limits apply during the drag
        popover.vc.render(snapshot: popover.coordinator.snapshot)
        #expect(limits(popover) == [before.limits(in: window).lock + 4, before.limits(in: window).unlock + 4])
        #expect(popover.coordinator.log == ["begin"])
        try popover.release(.gap)
        #expect(popover.coordinator.log == ["begin", "save", "end"])
        let after = popover.coordinator.snapshot.config
        #expect(after.limits(in: window).lock == before.limits(in: window).lock + 4)
        #expect(after.limits(in: other) == before.limits(in: other))

        choose(window, in: popover)
        #expect(popover.vc.rangeBar.lockHandle.accessibilityPerformDecrement())
        #expect(popover.coordinator.snapshot.config.limits(in: window).lock == before.limits(in: window).lock + 3)
        #expect(popover.coordinator.snapshot.config.limits(in: other) == before.limits(in: other))
    }

    @Test("Days and times can be changed, and VoiceOver reads them")
    func daysAndTimes() throws {
        let popover = PopoverHarness(.sample().scheduled(), now: .monday(12))
        let controls = popover.vc.scheduleControls
        #expect(controls.dayButtons.map(\.title).joined() == "MTWTFSS")
        #expect(controls.dayButtons.map(\.isOn) == [true, true, true, true, true, false, false])
        #expect(controls.dayButtons[6].accessibilityLabel() == "Sunday")
        controls.dayButtons[6].performClick(nil)
        controls.dayButtons[0].performClick(nil)
        #expect(popover.coordinator.snapshot.config.scheduleDays == [2, 3, 4, 5, 7])
        #expect(controls.dayButtons[6].isOn)
        #expect(controls.windowControl.selectedSegment == 1) // today is a Monday

        var shown: NSMenu?
        popover.vc.showMenu = { menu, _ in shown = menu }
        #expect([controls.startButton.title, controls.endButton.title] == ["9:00", "17:30"])
        #expect(controls.endButton.accessibilityValue() as? String == "17:30")
        controls.startButton.performClick(nil)
        var menu = try #require(shown)
        #expect(menu.items.first { $0.state == .on }?.title == "9:00")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "22:15"))
        controls.endButton.performClick(nil)
        menu = try #require(shown)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "6:00"))
        #expect(popover.coordinator.snapshot.config.scheduleStartMinutes == 22 * 60 + 15)
        #expect(popover.coordinator.snapshot.config.scheduleEndMinutes == 6 * 60)
        #expect(controls.startButton.title == "22:15")
    }
}

@MainActor
@Suite("Suggested limits in the popover")
struct SuggestionPopoverTests {
    private static let expected = RangeSuggestion(suggestedLock: -66, suggestedUnlock: -60)

    private func harness(_ snapshot: ProxLockSnapshot = .sample(rssi: -48)) -> PopoverHarness {
        PopoverHarness(snapshot, now: .monday(12)) { $0.learnedSignal = .desk }
    }

    @Test("Offers limits with marks on the bar, and changes nothing without a click")
    func offers() {
        let popover = harness()
        let bar = popover.vc.suggestionBar
        #expect(!bar.isHidden)
        #expect(bar.titleLabel.stringValue == "Try \u{2212}66 dBm and \u{2212}60 dBm")
        #expect(popover.vc.rangeBar.suggestion == Self.expected)
        #expect(popover.vc.rangeBar.signalShape.max() == 1)
        #expect(popover.coordinator.savedConfigs.isEmpty)
        #expect(limits(popover) == [-75, -65])
        #expect(PopoverHarness().vc.suggestionBar.isHidden)
    }

    @Test("Not offered while paused, without an iPhone or in the list of iPhones")
    func notOffered() {
        for snapshot in [ProxLockSnapshot.sample(.paused(until: nil)), .sample(.unconfigured, phone: nil, rssi: nil)] {
            let popover = harness(snapshot)
            #expect(popover.vc.suggestionBar.isHidden)
            #expect(popover.vc.rangeBar.suggestion == nil)
        }
        let popover = harness()
        popover.vc.setSettingsExpanded(true)
        #expect(!popover.vc.suggestionBar.isHidden)
        popover.vc.setPhonePickerOpen(true)
        #expect(popover.vc.suggestionBar.isHidden)
    }

    @Test("Use applies it, and Undo goes back and doesn't offer it again")
    func useAndUndo() {
        let popover = harness()
        let bar = popover.vc.suggestionBar
        bar.actionButton.performClick(nil)
        #expect(limits(popover) == [-66, -60])
        #expect(popover.coordinator.savedConfigs.count == 1)
        #expect(bar.titleLabel.stringValue == "Limits updated to \u{2212}66 and \u{2212}60 dBm")
        #expect(bar.actionButton.title == "Undo")
        #expect(bar.dismissButton.isHidden)
        #expect(popover.vc.rangeBar.suggestion == nil)

        bar.actionButton.performClick(nil)
        #expect(limits(popover) == [-75, -65])
        #expect(bar.isHidden)
        #expect(popover.coordinator.dismissedSuggestion == Self.expected)
    }

    @Test("Undo is gone after a change by hand or closing the popover")
    func undoEnds() {
        var popover = harness()
        popover.vc.suggestionBar.actionButton.performClick(nil)
        #expect(popover.vc.rangeBar.lockHandle.accessibilityPerformDecrement())
        #expect(popover.vc.suggestionBar.isHidden)
        #expect(popover.vc.rangeBar.lockHandle.accessibilityPerformIncrement())
        #expect(popover.vc.suggestionBar.isHidden)

        popover = harness()
        popover.vc.suggestionBar.actionButton.performClick(nil)
        popover.vc.popoverDidClose()
        popover.vc.popoverWillOpen()
        #expect(popover.vc.suggestionBar.isHidden)
        #expect(limits(popover) == [-66, -60])
    }

    @Test("With a schedule it changes and restores only the limits on screen")
    func scheduled() {
        let popover = harness(.sample(rssi: -48).scheduled())
        popover.vc.suggestionBar.actionButton.performClick(nil)
        let config = popover.coordinator.snapshot.config
        #expect(config.limits(in: .scheduled) == Self.expected.limits)
        #expect(config.limits(in: .normal) == ProxLockLimits(lock: -75, unlock: -65))
        choose(.normal, in: popover)
        #expect(popover.vc.suggestionBar.actionButton.title == "Use")
        choose(.scheduled, in: popover)
        popover.vc.suggestionBar.actionButton.performClick(nil)
        #expect(popover.coordinator.snapshot.config.limits(in: .scheduled) == ProxLockLimits(lock: -84, unlock: -72))
    }

    @Test("Dismiss hides it, and it stays put during a drag")
    func dismissAndDrag() throws {
        let popover = harness()
        let drag = try popover.press(.lock)
        try drag(12)
        popover.vc.render(snapshot: popover.coordinator.snapshot)
        #expect(popover.vc.suggestionBar.content == .suggestion(Self.expected))
        try drag(0)
        try popover.release(.lock)
        popover.vc.suggestionBar.dismissButton.performClick(nil)
        #expect(popover.coordinator.log.last == "dismiss")
        #expect(popover.vc.suggestionBar.isHidden)
        #expect(popover.coordinator.savedConfigs.isEmpty)
    }

    @Test("Settings shows how much was learned and resets it")
    func reset() throws {
        let popover = harness()
        var shown: NSMenu?
        popover.vc.showMenu = { menu, _ in shown = menu }
        #expect(popover.vc.learnedRow.value == "4 h 0 min")
        popover.vc.learnedRow.performClick(nil)
        try #require(shown).performActionForItem(at: 0)
        #expect(popover.coordinator.log.last == "reset learned")
        #expect(popover.vc.learnedRow.value == "Nothing yet")
        #expect(popover.vc.suggestionBar.isHidden)
        popover.vc.learnedRow.performClick(nil)
        #expect(shown?.items.first?.isEnabled == false)
    }
}
