import Foundation
import ProxLockCore
import Testing
@testable import ProxLockApp

private struct FakeInspector: ScreenStateInspecting {
    var sessionState: ScreenSessionState
    var idleSeconds: TimeInterval

    func currentSessionState() -> ScreenSessionState { sessionState }
    func isScreenLocked() -> Bool { sessionState == .locked }
    func isMainDisplayAsleep() -> Bool { false }
    func userIdleSeconds() -> TimeInterval { idleSeconds }
    func isAccessibilityTrusted() -> Bool { true }
}

@Suite("ScreenLockController")
struct ScreenLockControllerTests {
    private func result(_ sessionState: ScreenSessionState, idleSeconds: TimeInterval) -> ScreenLockResult {
        ScreenLockController(screenInspector: FakeInspector(sessionState: sessionState, idleSeconds: idleSeconds))
            .confirmScreenSaverLocked(timeoutMs: 200)
    }

    @Test("Screen saver counts as locked only once macOS reports the session locked")
    func screenSaverConfirmation() {
        #expect(result(.locked, idleSeconds: 60) == .locked)
        #expect(result(.unlocked, idleSeconds: 0) == .screensaverDismissed)
        guard case .failed = result(.unlocked, idleSeconds: 60) else {
            Issue.record("A Mac left open behind the screen saver must be reported")
            return
        }
    }
}
