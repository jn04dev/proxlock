import Foundation
import ProxLockCore

/// Signal strengths as shown on screen, with a real minus sign.
enum SignalText {
    static func dbm(_ value: Int) -> String {
        "\(number(value)) dBm"
    }

    static func number(_ value: Int) -> String {
        "\(value < 0 ? "\u{2212}" : "")\(abs(value))"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "Nothing yet" }
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }

    static func seconds(_ value: Int) -> String {
        value == 1 ? "1 second" : "\(value) seconds"
    }
}

/// The headline at the top of the popover.
struct PopoverStatus: Equatable {
    let zone: RangeZone
    let headline: String
    let detail: String

    /// - Parameters:
    ///   - config: Its limits for this moment decide the colour. During a drag these are the previewed ones.
    ///   - isAdjustingLimits: ProxLock doesn't lock during a drag, so no countdown is shown then.
    static func describe(
        _ snapshot: ProxLockSnapshot,
        config: ProxLockConfig,
        isAdjustingLimits: Bool = false,
        now: Date = Date()
    ) -> PopoverStatus {
        let rssi = snapshot.smoothedRssi
        let phone = shortName(config.selectedDeviceName)
        let limits = config.activeThresholds(at: now)
        let zone = RangeZone.classify(
            state: snapshot.state,
            rssi: rssi,
            lockThreshold: limits.lock,
            unlockThreshold: limits.unlock
        )

        if case .unconfigured = snapshot.state {
            return PopoverStatus(zone: .neutral, headline: "Choose your iPhone", detail: "Your Mac locks when it leaves")
        }
        if case let .paused(until) = snapshot.state {
            guard let until else {
                return PopoverStatus(zone: .neutral, headline: "Paused", detail: "Your Mac stays as it is")
            }
            let minutes = max(1, Int((until.timeIntervalSince(now) / 60).rounded(.up)))
            return PopoverStatus(zone: .neutral, headline: "Paused", detail: "Your Mac stays as it is for \(minutes) min")
        }
        if let problem = bluetoothHeadline(snapshot.bluetoothState) {
            return PopoverStatus(zone: .neutral, headline: problem, detail: "\(phone) can\u{2019}t be seen")
        }

        if isAdjustingLimits {
            return adjusting(state: snapshot.state, rssi: rssi, limits: (limits.lock, limits.unlock), phone: phone)
        }

        switch snapshot.state {
        case let .awayGrace(since):
            let left = max(1, Int((config.lockDelaySeconds - now.timeIntervalSince(since)).rounded(.up)))
            return PopoverStatus(zone: zone, headline: "Locking in \(left)s", detail: "\(phone) moved out of range")

        case .scanning, .presentUnlocked, .unconfigured, .paused: // the last two returned above
            return unlocked(zone: zone, snapshot: snapshot, phone: phone)

        case .lockedByProxLock:
            switch zone {
            case .red, .neutral:
                return PopoverStatus(zone: zone, headline: "Out of range", detail: "\(phone) is away \u{00B7} Mac locked")
            case .yellow:
                return PopoverStatus(
                    zone: zone,
                    headline: "Locked \u{00B7} Near range",
                    detail: "Bring \(phone) a little closer to unlock"
                )
            case .green:
                return PopoverStatus(zone: zone, headline: "Locked \u{00B7} In range", detail: "\(phone) is close enough to unlock")
            }

        case .lockedManually:
            return PopoverStatus(
                zone: zone,
                headline: "Locked manually",
                detail: snapshot.manualLockAwaitingDeparture
                    ? "Unlocks after \(phone) leaves and comes back"
                    : "Unlocks when \(phone) is close"
            )

        case .unlocking:
            return PopoverStatus(zone: zone, headline: "Unlocking\u{2026}", detail: "\(phone) is back in range")

        case let .unlockCooldown(until):
            let left = max(1, Int(until.timeIntervalSince(now).rounded(.up)))
            return PopoverStatus(
                zone: zone,
                headline: "Waiting to unlock",
                detail: snapshot.requireDepartureBeforeNextUnlock
                    ? "Unlock by hand, or take \(phone) away and back"
                    : "Tries again in \(left)s"
            )
        }
    }

    private static func unlocked(zone: RangeZone, snapshot: ProxLockSnapshot, phone: String) -> PopoverStatus {
        switch zone {
        case .green:
            return PopoverStatus(zone: zone, headline: "In range", detail: phone)
        case .yellow:
            return PopoverStatus(zone: zone, headline: "Near edge of range", detail: "\(phone) \u{00B7} close to lock limit")
        case .red:
            return PopoverStatus(
                zone: zone,
                headline: "Out of range",
                detail: snapshot.isActivitySuppressed
                    ? "Staying unlocked while you use your Mac"
                    : "\(phone) is below your lock limit"
            )
        case .neutral:
            return PopoverStatus(
                zone: zone,
                headline: "Looking for iPhone",
                detail: snapshot.scanMode == .lowPowerBackoff
                    ? "Staying unlocked while you use your Mac"
                    : "\(phone) \u{00B7} no signal yet"
            )
        }
    }

    /// The headline follows the limits under the pointer. The line below it stays one line long, so the
    /// bar doesn't move away while it is being dragged.
    private static func adjusting(state: ProxLockState, rssi: Double?, limits: (lock: Int, unlock: Int), phone: String) -> PopoverStatus {
        let isCountingDown: Bool
        if case .awayGrace = state { isCountingDown = true } else { isCountingDown = false }
        let zone = RangeZone.classify(
            state: isCountingDown && rssi != nil ? .presentUnlocked : state,
            rssi: rssi,
            lockThreshold: limits.lock,
            unlockThreshold: limits.unlock
        )
        let headline: String
        switch zone {
        case .green: headline = "In range"
        case .yellow: headline = "Near edge of range"
        case .red: headline = "Out of range"
        case .neutral: headline = "Setting limits"
        }
        return PopoverStatus(zone: zone, headline: headline, detail: phone)
    }

    static func bluetoothHeadline(_ state: BluetoothPowerState) -> String? {
        switch state {
        case .poweredOn, .unknown: return nil
        case .poweredOff: return "Bluetooth is off"
        case .unauthorized: return "Bluetooth not allowed"
        case .unsupported: return "Bluetooth unavailable"
        case .resetting: return "Bluetooth is restarting"
        }
    }

    /// Keeps the part of a sentence after a very long name on screen.
    static func shortName(_ name: String?) -> String {
        guard let name, !name.isEmpty else { return "Your iPhone" }
        return name.count <= 28 ? name : name.prefix(27).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }
}
