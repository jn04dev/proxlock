import AppKit
import ProxLockCore

/// Where the iPhone is on the range bar, which decides the colour of everything live in the popover.
enum RangeZone: Equatable, CaseIterable {
    /// At or above the unlock limit.
    case green
    /// Between the two limits.
    case yellow
    /// Below the lock limit, about to lock, or locked because the iPhone left.
    case red
    /// Paused, not set up, locked by hand, or no signal to judge by.
    case neutral

    static func classify(state: ProxLockState, rssi: Double?, lockThreshold: Int, unlockThreshold: Int) -> RangeZone {
        switch state {
        case .unconfigured, .paused, .lockedManually:
            return .neutral
        case .awayGrace:
            return .red
        case .lockedByProxLock where rssi == nil:
            return .red // the iPhone went so far away that its signal is gone
        case .lockedByProxLock, .scanning, .presentUnlocked, .unlocking, .unlockCooldown:
            guard let rssi else { return .neutral }
            if rssi >= Double(unlockThreshold) { return .green }
            return rssi >= Double(lockThreshold) ? .yellow : .red
        }
    }
}

extension NSColor {
    /// A colour that follows Light and Dark Mode by itself. Values are 0xRRGGBB.
    static func adaptive(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark])
            let isDark = match == .darkAqua || match == .vibrantDark
            let rgb = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: isDark ? darkAlpha : lightAlpha
            )
        }
    }
}

extension RangeZone {
    var dotColor: NSColor {
        switch self {
        case .green: return .adaptive(0x1F9D45, 0x30D158)
        case .yellow: return .adaptive(0xD98A00, 0xFFD60A)
        case .red: return .adaptive(0xD92D20, 0xFF453A)
        case .neutral: return .adaptive(0x8E9299, 0x7C8088)
        }
    }

    /// The soft ring around the status dot.
    var haloColor: NSColor {
        switch self {
        case .green: return .adaptive(0x1F9D45, 0x30D158, lightAlpha: 0.18, darkAlpha: 0.22)
        case .yellow: return .adaptive(0xD98A00, 0xFFD60A, lightAlpha: 0.20, darkAlpha: 0.24)
        case .red: return .adaptive(0xD92D20, 0xFF453A, lightAlpha: 0.20, darkAlpha: 0.26)
        case .neutral: return .clear
        }
    }

    var headingColor: NSColor {
        switch self {
        case .green: return .adaptive(0x155E2A, 0x5CE07E)
        case .yellow: return .adaptive(0x8A5300, 0xFFE047)
        case .red: return .adaptive(0xA61D15, 0xFF6961)
        case .neutral: return PopoverColor.primaryText
        }
    }

    var needleColor: NSColor {
        switch self {
        case .green: return .adaptive(0x1A8A3B, 0x30D158)
        case .yellow: return .adaptive(0xC97E00, 0xFFD60A)
        case .red: return .adaptive(0xD92D20, 0xFF453A)
        case .neutral: return .adaptive(0x6E7278, 0xA0A4AC)
        }
    }

    var pillFillColor: NSColor {
        switch self {
        case .green: return .adaptive(0xE2F7E8, 0x193822)
        case .yellow: return .adaptive(0xFFF4D6, 0x3E3214)
        case .red: return .adaptive(0xFEE7E5, 0x421D1C)
        case .neutral: return .adaptive(0xECEEF1, 0x34373D)
        }
    }

    var pillTextColor: NSColor {
        switch self {
        case .green: return .adaptive(0x145929, 0x6EE78F)
        case .yellow: return .adaptive(0x7A4900, 0xFFE266)
        case .red: return .adaptive(0x991B1B, 0xFF8A80)
        case .neutral: return .adaptive(0x4B4F55, 0xC7CAD0)
        }
    }

    var pillRingColor: NSColor {
        switch self {
        case .green: return .adaptive(0x1F9D45, 0x30D158, lightAlpha: 0.28, darkAlpha: 0.34)
        case .yellow: return .adaptive(0xD98A00, 0xFFD60A, lightAlpha: 0.32, darkAlpha: 0.34)
        case .red: return .adaptive(0xD92D20, 0xFF453A, lightAlpha: 0.30, darkAlpha: 0.38)
        case .neutral: return .clear
        }
    }

    /// The tint at the top edge of the popover, which fades out below the header.
    var washColor: NSColor {
        switch self {
        case .green: return .adaptive(0x1F9D45, 0x30D158, lightAlpha: 0.09, darkAlpha: 0.10)
        case .yellow: return .adaptive(0xE89B00, 0xFFD60A, lightAlpha: 0.11, darkAlpha: 0.09)
        case .red: return .adaptive(0xD92D20, 0xFF453A, lightAlpha: 0.08, darkAlpha: 0.12)
        case .neutral: return .clear
        }
    }

    /// The bar always shows all three zones. The one the iPhone is in is at full strength.
    func trackColor(isActive: Bool) -> NSColor {
        switch self {
        case .green: return isActive ? .adaptive(0x24A148, 0x30D158) : .adaptive(0xBCE5C8, 0x274A31)
        case .yellow: return isActive ? .adaptive(0xE89B00, 0xFFD60A) : .adaptive(0xF6DF9F, 0x594A22)
        case .red: return isActive ? .adaptive(0xE53935, 0xFF453A) : .adaptive(0xF3C2BF, 0x5A2E2E)
        case .neutral: return .adaptive(0xD5D7DB, 0x45484E)
        }
    }
}

/// Neutral surfaces shared by the popover's own controls.
enum PopoverColor {
    static var primaryText: NSColor { .adaptive(0x1D1D1F, 0xF2F2F4) }
    static var secondaryText: NSColor { .adaptive(0x5F6267, 0xA9ACB2) }
    static var hairline: NSColor { .adaptive(0x000000, 0xFFFFFF, lightAlpha: 0.10, darkAlpha: 0.13) }
    static var controlHover: NSColor { .adaptive(0x000000, 0xFFFFFF, lightAlpha: 0.05, darkAlpha: 0.07) }
    static var controlOn: NSColor { .adaptive(0x000000, 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.13) }
    static var controlPressed: NSColor { .adaptive(0x000000, 0xFFFFFF, lightAlpha: 0.15, darkAlpha: 0.20) }
    /// Marks for suggested limits, and the shape of the learned signal behind the bar.
    static var suggestion: NSColor { .adaptive(0xC26A00, 0xFFB454) }
    static var signalShape: NSColor { .adaptive(0x3F6EA8, 0x7FB0F0, lightAlpha: 0.24, darkAlpha: 0.32) }
    static var inset: NSColor { .adaptive(0x000000, 0xFFFFFF, lightAlpha: 0.04, darkAlpha: 0.055) }
}
