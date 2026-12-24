import AppKit
import Foundation
import Testing
@testable import ProxLockCore
@testable import ProxLockUI

@MainActor
@Suite("Range colours and headline")
struct PopoverStatusTests {
    private static let now = Date(timeIntervalSinceReferenceDate: 1_000)

    private static func zone(_ state: ProxLockState, _ rssi: Double?) -> RangeZone {
        RangeZone.classify(state: state, rssi: rssi, lockThreshold: -75, unlockThreshold: -65)
    }

    private static func status(_ snapshot: ProxLockSnapshot) -> PopoverStatus {
        PopoverStatus.describe(snapshot, config: snapshot.config, now: now)
    }

    @Test("States that follow the signal change colour exactly at the limits", arguments: [
        ProxLockState.scanning, .presentUnlocked, .lockedByProxLock,
        .unlocking(attemptAt: Date()), .unlockCooldown(until: Date())
    ])
    func boundaries(state: ProxLockState) {
        #expect(Self.zone(state, -100) == .red)
        #expect(Self.zone(state, -76) == .red)
        #expect(Self.zone(state, -75.1) == .red)
        #expect(Self.zone(state, -75) == .yellow)
        #expect(Self.zone(state, -66) == .yellow)
        #expect(Self.zone(state, -65.1) == .yellow)
        #expect(Self.zone(state, -65) == .green)
        #expect(Self.zone(state, -35) == .green)
    }

    @Test("Without a signal nothing is alarming, except when the iPhone left")
    func missingSignal() {
        #expect(Self.zone(.scanning, nil) == .neutral)
        #expect(Self.zone(.presentUnlocked, nil) == .neutral)
        #expect(Self.zone(.unlocking(attemptAt: Date()), nil) == .neutral)
        #expect(Self.zone(.unlockCooldown(until: Date()), nil) == .neutral)
        #expect(Self.zone(.lockedByProxLock, nil) == .red)
        #expect(Self.zone(.awayGrace(since: Date()), nil) == .red)
    }

    @Test("The countdown is always red, and paused, unset and locked by hand are always neutral",
          arguments: [nil, -76, -75, -66, -65] as [Double?])
    func fixedColours(rssi: Double?) {
        #expect(Self.zone(.awayGrace(since: Date()), rssi) == .red)
        #expect(Self.zone(.unconfigured, rssi) == .neutral)
        #expect(Self.zone(.paused(until: nil), rssi) == .neutral)
        #expect(Self.zone(.paused(until: Date()), rssi) == .neutral)
        #expect(Self.zone(.lockedManually, rssi) == .neutral)
    }

    @Test("Headline and detail while unlocked")
    func unlockedText() {
        #expect(Self.status(.sample(rssi: -58)) == PopoverStatus(zone: .green, headline: "In range", detail: "iPhone 16 Pro"))
        #expect(Self.status(.sample(rssi: -70)) == PopoverStatus(
            zone: .yellow, headline: "Near edge of range", detail: "iPhone 16 Pro \u{00B7} close to lock limit"
        ))
        #expect(Self.status(.sample(rssi: -80)).headline == "Out of range")
        #expect(Self.status(.sample(rssi: -80, isActivitySuppressed: true)).detail == "Staying unlocked while you use your Mac")
        #expect(Self.status(.sample(.scanning, rssi: nil)) == PopoverStatus(
            zone: .neutral, headline: "Looking for iPhone", detail: "iPhone 16 Pro \u{00B7} no signal yet"
        ))
        #expect(Self.status(.sample(.unconfigured, phone: nil, rssi: nil)).headline == "Choose your iPhone")
    }

    @Test("The countdown runs from the set delay to 1, never to 0")
    func countdown() {
        func headline(after seconds: TimeInterval) -> String {
            Self.status(.sample(.awayGrace(since: Self.now.addingTimeInterval(-seconds)), rssi: -80)).headline
        }
        #expect(headline(after: 0) == "Locking in 3s")
        #expect(headline(after: 0.4) == "Locking in 3s")
        #expect(headline(after: 1.2) == "Locking in 2s")
        #expect(headline(after: 5) == "Locking in 1s")
    }

    @Test("Headline and detail while locked")
    func lockedText() {
        #expect(Self.status(.sample(.lockedByProxLock, rssi: -84)) == PopoverStatus(
            zone: .red, headline: "Out of range", detail: "iPhone 16 Pro is away \u{00B7} Mac locked"
        ))
        #expect(Self.status(.sample(.lockedByProxLock, rssi: -70)) == PopoverStatus(
            zone: .yellow, headline: "Locked \u{00B7} Near range", detail: "Bring iPhone 16 Pro a little closer to unlock"
        ))
        #expect(Self.status(.sample(.lockedByProxLock, rssi: -60)).headline == "Locked \u{00B7} In range")
        #expect(Self.status(.sample(.lockedManually, awaitingDeparture: true)) == PopoverStatus(
            zone: .neutral, headline: "Locked manually", detail: "Unlocks after iPhone 16 Pro leaves and comes back"
        ))
        #expect(Self.status(.sample(.unlockCooldown(until: Self.now.addingTimeInterval(4)))).detail == "Tries again in 4s")
        #expect(Self.status(.sample(.unlockCooldown(until: Self.now), needsDeparture: true)).detail.contains("by hand"))
    }

    @Test("Paused says how long, and Bluetooth problems replace a claim about range")
    func pausedAndBluetoothText() {
        #expect(Self.status(.sample(.paused(until: nil))).detail == "Your Mac stays as it is")
        #expect(Self.status(.sample(.paused(until: Self.now.addingTimeInterval(41 * 60 + 5)))).detail == "Your Mac stays as it is for 42 min")
        for state in [ProxLockState.scanning, .lockedByProxLock, .presentUnlocked] {
            let off = Self.status(.sample(state, rssi: nil, bluetooth: .poweredOff))
            #expect(off.headline == "Bluetooth is off")
            #expect(off.zone == .neutral)
        }
        #expect(Self.status(.sample(.paused(until: nil), bluetooth: .poweredOff)).headline == "Paused")
    }

    @Test("Each range colour differs between Light and Dark Mode, and text on it stays readable")
    func paletteContrast() throws {
        func resolved(_ color: NSColor, _ name: NSAppearance.Name) throws -> NSColor {
            var result: NSColor?
            try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                result = color.usingColorSpace(.sRGB)
            }
            return try #require(result)
        }
        func luminance(_ color: NSColor) -> Double {
            func linear(_ value: CGFloat) -> Double {
                let value = Double(value)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        }
        func contrast(_ a: NSColor, _ b: NSColor) -> Double {
            let values = [luminance(a), luminance(b)].sorted()
            return (values[1] + 0.05) / (values[0] + 0.05)
        }
        for zone in RangeZone.allCases {
            #expect(try resolved(zone.dotColor, .aqua) != resolved(zone.dotColor, .darkAqua))
            for name in [NSAppearance.Name.aqua, .darkAqua, .vibrantDark] {
                #expect(try resolved(zone.pillFillColor, name).alphaComponent == 1)
                let ratio = try contrast(resolved(zone.pillTextColor, name), resolved(zone.pillFillColor, name))
                #expect(ratio >= 4.5, "\(zone) \(name.rawValue): \(ratio)")
            }
        }
    }
}
