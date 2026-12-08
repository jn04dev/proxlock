import ApplicationServices
import CoreGraphics
import Foundation
import ProxLockCore

protocol ScreenStateInspecting: Sendable {
    func currentSessionState() -> ScreenSessionState
    func isScreenLocked() -> Bool
    func isMainDisplayAsleep() -> Bool
    func userIdleSeconds() -> TimeInterval
    func isAccessibilityTrusted() -> Bool
}

struct SystemScreenStateInspector: ScreenStateInspecting {
    /// Distinguishes active unlocked console sessions, locked console sessions, and off-console /
    /// unknown sessions (e.g., fast user switching) so unlock fails closed and off-console state
    /// can never falsely count as an unlock.
    func currentSessionState() -> ScreenSessionState {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return .unknown
        }
        guard session["kCGSSessionOnConsoleKey"] != nil else {
            return .unknown
        }
        let onConsole = Self.boolValue(session["kCGSSessionOnConsoleKey"])
        guard onConsole else {
            return .offConsole
        }
        let screenLocked = Self.boolValue(session["CGSSessionScreenIsLocked"])
        return screenLocked ? .locked : .unlocked
    }

    func isScreenLocked() -> Bool {
        currentSessionState() == .locked
    }

    func isMainDisplayAsleep() -> Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    func userIdleSeconds() -> TimeInterval {
        // kCGAnyInputEventType is defined as (~0) in CGEventTypes.h.
        let anyInput = CGEventType(rawValue: UInt32.max)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        guard idle.isFinite, idle >= 0 else {
            return 0
        }
        return idle
    }

    func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    @MainActor
    func promptAccessibilityTrust() {
        let options: NSDictionary = ["AXTrustedCheckOptionPrompt": true]
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private static func boolValue(_ raw: Any?) -> Bool {
        if let boolVal = raw as? Bool {
            return boolVal
        }
        if let numVal = raw as? NSNumber {
            return numVal.boolValue
        }
        return false
    }
}
