import Foundation
import Testing
@testable import ProxLockCore

@Suite("Different limits by time")
struct ProxLockScheduleTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 4 January 2027 is a Monday, so the day of the month minus 3 is the ISO weekday.
    private static func date(_ isoDay: Int, _ hour: Int, _ minute: Int = 0, second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: 3 + isoDay, hour: hour, minute: minute, second: second))!
    }

    private static func config(_ start: Int, _ end: Int, days: Set<Int> = [1, 2, 3, 4, 5], enabled: Bool = true) -> ProxLockConfig {
        ProxLockConfig(
            scheduleEnabled: enabled, scheduleDays: days, scheduleStartMinutes: start, scheduleEndMinutes: end,
            scheduleLockThreshold: -84, scheduleUnlockThreshold: -72
        )
    }

    private static func isScheduled(_ config: ProxLockConfig, _ date: Date) -> Bool {
        let active = config.activeThresholds(at: date, calendar: calendar)
        #expect(active.lock == (active.isScheduledWindow ? -84 : -75))
        #expect(active.unlock == (active.isScheduledWindow ? -72 : -65))
        return active.isScheduledWindow
    }

    @Test("A window within one day includes its start and not its end, on the chosen days only")
    func sameDay() {
        let config = Self.config(9 * 60, 17 * 60 + 30)
        #expect(!Self.isScheduled(config, Self.date(1, 8, 59, second: 59)))
        #expect(Self.isScheduled(config, Self.date(1, 9)))
        #expect(Self.isScheduled(config, Self.date(5, 17, 29, second: 59)))
        #expect(!Self.isScheduled(config, Self.date(5, 17, 30)))
        #expect(!Self.isScheduled(config, Self.date(6, 12)))
        #expect(!Self.isScheduled(config, Self.date(7, 12)))
        #expect(!Self.isScheduled(Self.config(9 * 60, 17 * 60, enabled: false), Self.date(1, 12)))
        #expect(!Self.isScheduled(Self.config(9 * 60, 17 * 60, days: []), Self.date(1, 12)))
    }

    @Test("A window past midnight belongs to the day it starts on")
    func midnight() {
        let weekdays = Self.config(22 * 60, 6 * 60)
        #expect(Self.isScheduled(weekdays, Self.date(2, 0, 30))) // began Monday
        #expect(Self.isScheduled(weekdays, Self.date(2, 2)))
        #expect(!Self.isScheduled(weekdays, Self.date(2, 6)))
        #expect(!Self.isScheduled(weekdays, Self.date(1, 0, 30))) // Sunday is not chosen
        #expect(Self.isScheduled(weekdays, Self.date(1, 22)))
        #expect(Self.isScheduled(weekdays, Self.date(6, 0, 30))) // began Friday
        #expect(!Self.isScheduled(weekdays, Self.date(6, 22)))
        let sunday = Self.config(22 * 60, 6 * 60, days: [7])
        #expect(Self.isScheduled(sunday, Self.date(8, 0, 30))) // Monday, began Sunday
        #expect(!Self.isScheduled(sunday, Self.date(7, 0, 30)))
    }

    @Test("The same start and end lasts 24 hours from the start of each chosen day")
    func equalStartAndEnd() {
        let config = Self.config(9 * 60, 9 * 60, days: [1])
        #expect(!Self.isScheduled(config, Self.date(1, 8, 59)))
        #expect(Self.isScheduled(config, Self.date(1, 9)))
        #expect(Self.isScheduled(config, Self.date(2, 8, 59)))
        #expect(!Self.isScheduled(config, Self.date(2, 9)))
        let wholeDay = Self.config(0, 0, days: [1])
        #expect(Self.isScheduled(wholeDay, Self.date(1, 0)))
        #expect(Self.isScheduled(wholeDay, Self.date(1, 23, 59)))
        #expect(!Self.isScheduled(wholeDay, Self.date(2, 0)))
    }

    @Test("Settings from v0.2.0 load with the schedule off, and new ones survive saving")
    func persistence() throws {
        let old = try JSONDecoder().decode(ProxLockConfig.self, from: Data(#"{"lockThreshold": -80, "unlockThreshold": -70}"#.utf8))
        #expect(!old.scheduleEnabled)
        #expect(old.scheduleDays == [1, 2, 3, 4, 5])
        #expect(old.scheduleStartMinutes == 540)
        #expect(old.scheduleEndMinutes == 1050)
        let active = old.activeThresholds(at: Self.date(1, 12), calendar: Self.calendar)
        #expect(active.lock == -80)
        #expect(active.unlock == -70)
        #expect(!active.isScheduledWindow)

        let config = Self.config(22 * 60, 6 * 60 + 15, days: [2, 7])
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(ProxLockConfig.self, from: data) == config)
        #expect(String(decoding: data, as: UTF8.self).contains(#""scheduleLockThreshold":-84"#))

        let broken = try JSONDecoder().decode(ProxLockConfig.self, from: Data("""
        {"scheduleEnabled": true, "scheduleDays": [0, 3, 9], "scheduleStartMinutes": -5, "scheduleEndMinutes": 9999,
         "scheduleLockThreshold": -20, "scheduleUnlockThreshold": -200}
        """.utf8))
        #expect(broken.scheduleDays == [3])
        #expect(broken.scheduleStartMinutes == 0)
        #expect(broken.scheduleEndMinutes == 1439)
        #expect(broken.limits(in: .scheduled) == ProxLockLimits(lock: -50, unlock: -45))
    }

    @Test("Turning the schedule on starts with the normal limits, then each pair moves alone")
    func firstUse() throws {
        var config = ProxLockConfig()
        config.setLockThreshold(-85)
        config = try JSONDecoder().decode(ProxLockConfig.self, from: JSONEncoder().encode(config))
        config.setUnlockThreshold(-70)
        config.setScheduleEnabled(true)
        #expect(config.limits(in: .scheduled) == ProxLockLimits(lock: -85, unlock: -70))
        config.setLockThreshold(-80)
        #expect(config.scheduleLockThreshold == -85)
        config.setLimits(ProxLockLimits(lock: -60, unlock: -50), in: .scheduled)
        #expect(config.limits(in: .normal) == ProxLockLimits(lock: -80, unlock: -70))
        config.setScheduleEnabled(false)
        config.setScheduleEnabled(true)
        #expect(config.scheduleLockThreshold == -60)
    }

    // MARK: Engine

    private func makeEngine(_ config: ProxLockConfig, at now: Date) -> ProxLockEngine {
        var config = config
        config.selectedDeviceID = UUID()
        config.setEmaAlpha(1)
        return ProxLockEngine(config: config, initialBluetoothState: .poweredOn, now: now, calendar: Self.calendar)
    }

    @Test("Locking uses the limits of the moment")
    func engineLocks() {
        let before = Self.date(1, 17, 29, second: 50)
        var engine = makeEngine(Self.config(9 * 60, 17 * 60 + 30), at: before)
        func locks(during offsets: ClosedRange<Int>) -> Bool {
            offsets.contains { second in
                let now = before.addingTimeInterval(TimeInterval(second))
                engine.handle(.rssiSample(rssi: -80, at: now))
                return engine.handle(.tick(at: now, userIdleSeconds: 100, sessionState: .unlocked))
                    .contains(.lockScreen(.instantLockAndSleep))
            }
        }
        #expect(!locks(during: 0...9)) // work hours lock below -84
        #expect(engine.state == .presentUnlocked)
        #expect(locks(during: 10...14)) // other times lock below -75
    }

    private func isUnlocking(_ engine: ProxLockEngine) -> Bool {
        if case .unlocking = engine.state { return true }
        return false
    }

    /// Locked by ProxLock before 9:00 with the iPhone at -80. It is at `rssi` from 8:59:50, and work
    /// hours (unlock above -72) begin ten seconds later.
    private func lockedAcrossStart(rssi: Int) -> (ProxLockEngine, Date) {
        let start = Self.date(1, 8, 59, second: 40)
        var engine = makeEngine(Self.config(9 * 60, 17 * 60), at: start)
        for second in 0...30 {
            let now = start.addingTimeInterval(TimeInterval(second))
            engine.handle(.rssiSample(rssi: second < 10 ? -80 : rssi, at: now))
            let session: ScreenSessionState = engine.state == .lockedByProxLock ? .locked : .unlocked
            engine.handle(.tick(at: now, userIdleSeconds: 100, sessionState: session))
        }
        return (engine, start.addingTimeInterval(30))
    }

    @Test("The clock alone never unlocks the Mac")
    func clockDoesNotUnlock() {
        // -70 is above the new unlock limit (-72) but not the one from before (-65).
        var (engine, now) = lockedAcrossStart(rssi: -70)
        #expect(engine.state == .lockedByProxLock)
        engine.handle(.rssiSample(rssi: -64, at: now.addingTimeInterval(1)))
        #expect(isUnlocking(engine)) // coming closer still does

        // So does leaving and coming back to where the new limit allows it.
        (engine, now) = lockedAcrossStart(rssi: -70)
        for second in 1...5 {
            engine.handle(.rssiSample(rssi: -90, at: now.addingTimeInterval(TimeInterval(second))))
        }
        engine.handle(.rssiSample(rssi: -70, at: now.addingTimeInterval(6)))
        #expect(isUnlocking(engine))
    }

    @Test("The clock alone doesn't count as leaving after locking by hand", arguments: [false, true])
    func clockIsNoDeparture(leaves: Bool) {
        // Work hours lock below -84 until 17:00. From then on -80 would be below the lock limit (-75).
        let start = Self.date(1, 16, 59, second: 50)
        var engine = makeEngine(Self.config(9 * 60, 17 * 60), at: start)
        for second in 0...60 {
            let now = start.addingTimeInterval(TimeInterval(second))
            let isAway = leaves && second > 30
            engine.handle(.rssiSample(rssi: isAway ? -90 : -80, at: now))
            engine.handle(.tick(at: now, userIdleSeconds: 100, sessionState: second < 2 ? .unlocked : .locked))
        }
        #expect(engine.state == .lockedManually)
        #expect(engine.manualLockAwaitingDeparture == !leaves)
    }
}
