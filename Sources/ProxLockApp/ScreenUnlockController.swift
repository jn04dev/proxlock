import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import os
import ProxLockCore

enum ScreenUnlockError: Error, Equatable, Sendable {
    case alreadyInFlight
    case accessibilityNotGranted
    case screenNotLocked
    case cancelled
    case keychainFailure(KeychainPasswordError)
    case invalidPasswordEncoding
    case eventSourceCreationFailed
}

/// Hardened single-flight screen unlock executor.
///
/// Safety invariants enforced on every attempt:
/// 1. Single-flight: refuses overlapping attempts until the active attempt completes or aborts.
/// 2. Best-effort early abort on `com.apple.screenIsUnlocked` notification, paired with the
///    authoritative per-keystroke fail-closed `CGSessionCopyCurrentDictionary()` check.
/// 3. Fail-closed screen-lock preconditions: verifies `isScreenLocked() == true` (requiring both
///    `CGSSessionScreenIsLocked` and `kCGSSessionOnConsoleKey`) before touching Keychain, while
///    waiting adaptively for display wake, immediately before every injected character, and
///    immediately before Return.
/// 4. Zeroization: wipes every owned password byte buffer and UTF-16 character slice with `memset_s`
///    inside `defer` blocks on every exit path.
final class ScreenUnlockController: @unchecked Sendable {
    private final class CancellationToken: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock(initialState: false)

        var isCancelled: Bool {
            lock.withLock { $0 }
        }

        func cancel() {
            lock.withLock { $0 = true }
        }
    }

    private static let returnKeyCode: CGKeyCode = 0x24
    private static let displayWakeMaxWaitMs: Int = 1_500
    private static let focusSettleMs: Int = 300
    private static let pollSliceMs: Int = 30
    private static let interKeyDelayUs: useconds_t = 8_000

    private let keychainStore: KeychainPasswordStore
    private let screenInspector: any ScreenStateInspecting
    private let unlockQueue = DispatchQueue(label: "com.jn04dev.proxlock.unlock", qos: .userInitiated)
    private let activeTokenLock = OSAllocatedUnfairLock<CancellationToken?>(initialState: nil)
    private var unlockObserver: NSObjectProtocol?

    init(
        keychainStore: KeychainPasswordStore,
        screenInspector: any ScreenStateInspecting = SystemScreenStateInspector()
    ) {
        self.keychainStore = keychainStore
        self.screenInspector = screenInspector

        // Best-effort early abort on unlock notification; per-keystroke CGSession checks below
        // are the authoritative guard on `unlockQueue`.
        self.unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.abortCurrentAttempt()
        }
    }

    deinit {
        if let observer = unlockObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    func attemptUnlock(completion: @escaping @Sendable (Result<Void, ScreenUnlockError>) -> Void) {
        let token = CancellationToken()
        let acquired = activeTokenLock.withLock { current -> Bool in
            guard current == nil else { return false }
            current = token
            return true
        }

        guard acquired else {
            completion(.failure(.alreadyInFlight))
            return
        }

        unlockQueue.async { [weak self] in
            guard let self else {
                completion(.failure(.cancelled))
                return
            }

            let result = self.executeUnlock(token: token)
            self.activeTokenLock.withLock { current in
                if current === token {
                    current = nil
                }
            }
            completion(result)
        }
    }

    func abortCurrentAttempt() {
        let current = activeTokenLock.withLock { $0 }
        current?.cancel()
    }

    private func executeUnlock(token: CancellationToken) -> Result<Void, ScreenUnlockError> {
        // Precondition 1: Verify permissions and locked console session BEFORE reading Keychain.
        guard !token.isCancelled else {
            return .failure(.cancelled)
        }
        guard screenInspector.isAccessibilityTrusted() else {
            return .failure(.accessibilityNotGranted)
        }
        guard screenInspector.isScreenLocked() else {
            return .failure(.screenNotLocked)
        }

        // Retrieve password bytes from Keychain (non-interactive).
        let secureBytes: SecureBytes
        do {
            secureBytes = try keychainStore.retrievePasswordBytes()
        } catch let error as KeychainPasswordError {
            return .failure(.keychainFailure(error))
        } catch {
            return .failure(.keychainFailure(.unexpectedPayload))
        }
        defer {
            secureBytes.wipe()
        }

        guard var chunks = secureBytes.extractUTF16ScalarChunks(), !chunks.isEmpty else {
            return .failure(.invalidPasswordEncoding)
        }
        defer {
            for index in chunks.indices {
                SecureBytes.wipeUInt16Array(&chunks[index])
            }
        }
        // Raw UTF-8 copy is no longer needed once UTF-16 scalar chunks are built.
        secureBytes.wipe()

        // Wake the display cleanly and always release the power assertion.
        var assertionID: IOPMAssertionID = 0
        let wakeResult = IOPMAssertionDeclareUserActivity(
            "ProxLock proximity unlock" as CFString,
            kIOPMUserActiveLocal,
            &assertionID
        )
        defer {
            if wakeResult == kIOReturnSuccess, assertionID != 0 {
                IOPMAssertionRelease(assertionID)
            }
        }

        // Adaptively wait for display to wake (up to 1.5s) while continuously checking cancellation
        // and locked state so first password characters are not dropped by a waking panel.
        var waitedMs = 0
        while screenInspector.isMainDisplayAsleep() && waitedMs < Self.displayWakeMaxWaitMs {
            if token.isCancelled {
                return .failure(.cancelled)
            }
            if !screenInspector.isScreenLocked() {
                return .failure(.screenNotLocked)
            }
            usleep(useconds_t(Self.pollSliceMs * 1_000))
            waitedMs += Self.pollSliceMs
        }

        // Allow the Lock Screen password field to take focus after display wake.
        let settleSlices = Self.focusSettleMs / Self.pollSliceMs
        for _ in 0..<settleSlices {
            if token.isCancelled {
                return .failure(.cancelled)
            }
            if !screenInspector.isScreenLocked() {
                return .failure(.screenNotLocked)
            }
            usleep(useconds_t(Self.pollSliceMs * 1_000))
        }

        // Precondition 2: Re-verify screen is STILL locked immediately before typing.
        guard !token.isCancelled else {
            return .failure(.cancelled)
        }
        guard screenInspector.isScreenLocked() else {
            return .failure(.screenNotLocked)
        }

        guard let eventSource = CGEventSource(stateID: .privateState) else {
            return .failure(.eventSourceCreationFailed)
        }

        // Inject each Unicode scalar (with surrogate pairs intact), checking locked state before
        // every single character.
        for index in chunks.indices {
            if token.isCancelled {
                return .failure(.cancelled)
            }
            if !screenInspector.isScreenLocked() {
                return .failure(.screenNotLocked)
            }

            let posted = chunks[index].withUnsafeBufferPointer { buffer -> Bool in
                guard let base = buffer.baseAddress, !buffer.isEmpty else { return false }
                guard let keyDown = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: true),
                      let keyUp = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: false) else {
                    return false
                }
                keyDown.flags = []
                keyUp.flags = []
                keyDown.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
                keyUp.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
                keyDown.post(tap: .cghidEventTap)
                keyUp.post(tap: .cghidEventTap)
                return true
            }

            // Immediately wipe this character slice as soon as it has been posted.
            SecureBytes.wipeUInt16Array(&chunks[index])

            guard posted else {
                return .failure(.eventSourceCreationFailed)
            }

            usleep(Self.interKeyDelayUs)
        }

        // Precondition 3: Re-verify screen is STILL locked before pressing Return.
        guard !token.isCancelled else {
            return .failure(.cancelled)
        }
        guard screenInspector.isScreenLocked() else {
            return .failure(.screenNotLocked)
        }

        guard let returnDown = CGEvent(keyboardEventSource: eventSource, virtualKey: Self.returnKeyCode, keyDown: true),
              let returnUp = CGEvent(keyboardEventSource: eventSource, virtualKey: Self.returnKeyCode, keyDown: false) else {
            return .failure(.eventSourceCreationFailed)
        }
        returnDown.flags = []
        returnUp.flags = []
        returnDown.post(tap: .cghidEventTap)
        returnUp.post(tap: .cghidEventTap)

        return .success(())
    }
}
