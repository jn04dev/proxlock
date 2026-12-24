import Foundation
import ProxLockCore

/// Something that went wrong while locking or unlocking, and what the person can do about it.
public struct ProxLockWarning: Equatable, Sendable {
    public enum Remedy: Equatable, Sendable {
        case allowAccessibility
        case updatePassword
        case openLockScreenSettings
    }

    public let message: String
    public let remedy: Remedy?

    public init(_ message: String, remedy: Remedy? = nil) {
        self.message = message
        self.remedy = remedy
    }
}

/// One message in the attention banner, with at most one button.
struct AttentionItem: Equatable {
    enum Kind: Equatable {
        case bluetoothPermission, bluetoothOff, bluetoothUnsupported
        case unlockPaused, warning, passwordRejected
        case accessibility, passwordMissing
        case pairing, updateFailed
    }

    enum Action: Equatable {
        case openBluetoothPrivacy, openBluetooth, openAccessibility, openLockScreen, setPassword, retryUpdate
    }

    enum Tone: Equatable {
        case warning, error
    }

    let kind: Kind
    let tone: Tone
    let message: String
    var buttonTitle: String?
    var action: Action?
    var help: String?

    /// Everything that needs fixing now, most important first.
    @MainActor
    static func current(for snapshot: ProxLockSnapshot, coordinator: any ProxLockPopoverCoordinating) -> [AttentionItem] {
        var items: [AttentionItem] = []
        let warning = coordinator.lastStatusWarning.flatMap { $0.message.isEmpty ? nil : $0 }

        switch snapshot.bluetoothState {
        case .unauthorized:
            items.append(AttentionItem(
                kind: .bluetoothPermission, tone: .error,
                message: "ProxLock can\u{2019}t work until you allow Bluetooth.",
                buttonTitle: "Allow", action: .openBluetoothPrivacy
            ))
        case .poweredOff:
            items.append(AttentionItem(
                kind: .bluetoothOff, tone: .error,
                message: "ProxLock needs Bluetooth to see your iPhone.",
                buttonTitle: "Open Bluetooth", action: .openBluetooth
            ))
        case .unsupported:
            items.append(AttentionItem(
                kind: .bluetoothUnsupported, tone: .error,
                message: "This Mac doesn\u{2019}t support the Bluetooth that ProxLock needs."
            ))
        case .poweredOn, .resetting, .unknown:
            break
        }

        if snapshot.isAutoUnlockLockedOut {
            items.append(AttentionItem(
                kind: .unlockPaused, tone: .error,
                message: "Auto-unlock paused after \(snapshot.consecutiveUnconfirmedUnlockAttempts) failed attempts. Unlock by hand or update your password.",
                buttonTitle: "Update Password", action: .setPassword
            ))
        }
        if let warning {
            items.append(item(for: warning, hasSavedPassword: coordinator.hasSavedPassword))
        }
        if snapshot.typedPasswordDidNotUnlock, coordinator.hasSavedPassword, !snapshot.isAutoUnlockLockedOut {
            items.append(AttentionItem(
                kind: .passwordRejected, tone: .warning,
                message: "ProxLock typed your saved password, but the Mac stayed locked. If your password changed, update it here.",
                buttonTitle: "Update Password", action: .setPassword
            ))
        }
        if !coordinator.isAccessibilityTrusted, warning?.remedy != .allowAccessibility {
            items.append(AttentionItem(
                kind: .accessibility, tone: .warning,
                message: "ProxLock can lock, but not unlock, until you allow Accessibility.",
                buttonTitle: "Allow", action: .openAccessibility
            ))
        }
        if !coordinator.hasSavedPassword, warning?.remedy != .updatePassword {
            items.append(AttentionItem(
                kind: .passwordMissing, tone: .warning,
                message: "ProxLock can lock, but not unlock, until you save your login password.",
                buttonTitle: "Set Password", action: .setPassword,
                help: "Stored only in this Mac\u{2019}s login Keychain"
            ))
        }
        if let pairing = pairingItem(for: snapshot, pairingState: coordinator.pairingState) {
            items.append(pairing)
        }
        if case let .failed(reason) = coordinator.updateState {
            items.append(AttentionItem(
                kind: .updateFailed, tone: .warning,
                message: "Update failed. \(reason)",
                buttonTitle: "Try Again", action: .retryUpdate
            ))
        }
        return items
    }

    private static func item(for warning: ProxLockWarning, hasSavedPassword: Bool) -> AttentionItem {
        var item = AttentionItem(kind: .warning, tone: .warning, message: warning.message)
        switch warning.remedy {
        case .allowAccessibility:
            item.buttonTitle = "Allow"
            item.action = .openAccessibility
        case .updatePassword:
            item.buttonTitle = hasSavedPassword ? "Update Password" : "Set Password"
            item.action = .setPassword
        case .openLockScreenSettings:
            item.buttonTitle = "Open Lock Screen"
            item.action = .openLockScreen
        case nil:
            break
        }
        return item
    }

    private static func pairingItem(for snapshot: ProxLockSnapshot, pairingState: TargetPairingState) -> AttentionItem? {
        // Pairing can only be checked while Bluetooth is being used, so it isn't the problem otherwise.
        guard snapshot.config.selectedDeviceID != nil else { return nil }
        if case .paused = snapshot.state { return nil }
        switch snapshot.bluetoothState {
        case .poweredOn, .unknown: break
        case .poweredOff, .unauthorized, .unsupported, .resetting: return nil
        }

        switch pairingState {
        case .unconfigured, .checking, .paired:
            return nil
        case .unpaired:
            return AttentionItem(
                kind: .pairing, tone: .warning,
                message: "Your iPhone\u{2019}s Bluetooth ID is temporary. Pair it with this Mac once, then choose it again under Phone.",
                buttonTitle: "Open Bluetooth", action: .openBluetooth,
                help: "Open Settings > Bluetooth on your iPhone, then connect it once in Bluetooth settings on this Mac, or use the same Apple Account on both. Its ID then stays the same."
            )
        case let .unverified(reason):
            return AttentionItem(
                kind: .pairing, tone: .warning,
                message: reason,
                buttonTitle: "Open Bluetooth", action: .openBluetooth,
                help: "ProxLock couldn\u{2019}t confirm that this iPhone\u{2019}s Bluetooth ID is permanent"
            )
        }
    }
}
