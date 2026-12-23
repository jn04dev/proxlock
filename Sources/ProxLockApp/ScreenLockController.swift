import AppKit
import Darwin
import Foundation
import IOKit
import ProxLockCore

enum ScreenLockResult: Equatable, Sendable {
    case locked
    case screensaverDismissed
    case failed(String)
}

final class ScreenLockController: Sendable {
    private typealias SACLockScreenImmediateFn = @convention(c) () -> Void

    private static let loginFrameworkPath = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
    private static let cgSessionPath = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
    private let lockQueue = DispatchQueue(label: "com.jn04dev.proxlock.lock", qos: .userInitiated)
    private let screenInspector: any ScreenStateInspecting

    init(screenInspector: any ScreenStateInspecting = SystemScreenStateInspector()) {
        self.screenInspector = screenInspector
    }

    func lock(action: WalkAwayAction, completion: @escaping @Sendable (ScreenLockResult) -> Void) {
        switch action {
        case .instantLockAndSleep:
            lockImmediatelyAndSleepDisplay(completion: completion)
        case .screensaver:
            startScreenSaver(completion: completion)
        }
    }

    private func lockImmediatelyAndSleepDisplay(completion: @escaping @Sendable (ScreenLockResult) -> Void) {
        lockQueue.async {
            // Primary path: SACLockScreenImmediate.
            if Self.invokeSACLockScreenImmediate() {
                if self.waitForSecuredSession(timeoutMs: 1_500) {
                    self.sleepDisplay()
                    completion(.locked)
                    return
                }
            }

            // Fallback path: if SACLockScreenImmediate failed to invoke OR failed to confirm a
            // secured session within the confirmation window, try CGSession -suspend once and
            // confirm the session is secured before sleeping the display.
            if Self.invokeCGSessionSuspend() {
                if self.waitForSecuredSession(timeoutMs: 1_500) {
                    self.sleepDisplay()
                    completion(.locked)
                    return
                }
            }

            completion(.failed("Unable to confirm Mac session lock; check macOS lock settings."))
        }
    }

    private func waitForSecuredSession(timeoutMs: Int) -> Bool {
        let sliceMs = 100
        let iterations = max(1, timeoutMs / sliceMs)
        for _ in 0..<iterations {
            let state = screenInspector.currentSessionState()
            // Only confirmed locked or confirmed off-console proves the session was secured;
            // `.unknown` (failed session query) keeps polling and fails closed.
            if state == .locked || state == .offConsole {
                return true
            }
            usleep(useconds_t(sliceMs * 1_000))
        }
        return false
    }

    private func sleepDisplay() {
        if !Self.sleepDisplayViaIOKit() {
            Self.sleepDisplayViaPmset()
        }
    }

    private func startScreenSaver(completion: @escaping @Sendable (ScreenLockResult) -> Void) {
        Task { @MainActor in
            let url = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                if let error {
                    completion(.failed("Could not start Screen Saver: \(error.localizedDescription)"))
                } else {
                    self.lockQueue.async {
                        completion(self.confirmScreenSaverLocked())
                    }
                }
            }
        }
    }

    /// macOS decides whether the screen saver also locks the Mac, so check that it did. The default
    /// wait covers the "require password after 5 seconds" setting.
    func confirmScreenSaverLocked(timeoutMs: Int = 8_000) -> ScreenLockResult {
        let startedAt = Date()
        if waitForSecuredSession(timeoutMs: timeoutMs) {
            return .locked
        }
        // Input since the screen saver started means someone is back and dismissed it.
        if screenInspector.userIdleSeconds() < Date().timeIntervalSince(startedAt) {
            return .screensaverDismissed
        }
        return .failed("The screen saver started but your Mac did not lock. In System Settings > Lock Screen, require a password immediately after the screen saver begins.")
    }

    private static func invokeSACLockScreenImmediate() -> Bool {
        guard let handle = dlopen(loginFrameworkPath, RTLD_LAZY | RTLD_LOCAL) else {
            return false
        }
        defer {
            dlclose(handle)
        }
        guard let symbol = dlsym(handle, "SACLockScreenImmediate") else {
            return false
        }
        let fn = unsafeBitCast(symbol, to: SACLockScreenImmediateFn.self)
        fn()
        return true
    }

    private static func invokeCGSessionSuspend() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: cgSessionPath) else {
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cgSessionPath)
        process.arguments = ["-suspend"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func sleepDisplayViaIOKit() -> Bool {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/IOResources/IODisplayWrangler")
        guard entry != MACH_PORT_NULL else {
            return false
        }
        defer {
            IOObjectRelease(entry)
        }
        let result = IORegistryEntrySetCFProperty(entry, "IORequestIdle" as CFString, kCFBooleanTrue)
        return result == KERN_SUCCESS
    }

    private static func sleepDisplayViaPmset() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
