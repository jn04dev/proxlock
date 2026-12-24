import Foundation
import ProxLockCore
import Testing
@testable import ProxLockApp

@MainActor
@Suite("Saved learned signal")
struct SignalLearningTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "proxlock-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    private func use(_ learning: SignalLearning, seconds: ClosedRange<Int>) {
        let config = ProxLockConfig(selectedDeviceID: UUID())
        for second in seconds {
            let now = Date(timeIntervalSinceReferenceDate: TimeInterval(second))
            learning.observe(
                ProxLockSnapshot(
                    state: .presentUnlocked, rawRssi: -50, smoothedRssi: -50, lastValidSampleAt: now,
                    bluetoothState: .poweredOn, scanMode: .active, manualLockAwaitingDeparture: false,
                    requireDepartureBeforeNextUnlock: false, consecutiveUnconfirmedUnlockAttempts: 0,
                    isAutoUnlockLockedOut: false, isActivitySuppressed: true, config: config
                ),
                sessionState: .unlocked, isDisplayAsleep: false, userIdleSeconds: 0, at: now
            )
        }
    }

    @Test("Saves about once a minute and when asked, and loads again")
    func savesAndLoads() throws {
        try withDefaults { defaults in
            let learning = SignalLearning(defaults: defaults)
            use(learning, seconds: 0...59)
            #expect(defaults.data(forKey: SignalLearning.learnedKey) == nil)
            use(learning, seconds: 60...70)
            #expect(SignalLearning(defaults: defaults).learned.activeSeconds == 60)
            learning.save()
            learning.dismiss(RangeSuggestion(suggestedLock: -66, suggestedUnlock: -60))
            let loaded = SignalLearning(defaults: defaults)
            #expect(loaded.learned == LearnedSignal(counts: [-50: 71], activeSeconds: 70))
            #expect(loaded.dismissed == RangeSuggestion(suggestedLock: -66, suggestedUnlock: -60))
        }
    }

    @Test("Choosing another iPhone or forgetting it deletes everything, choosing the same one doesn't")
    func phoneChange() throws {
        try withDefaults { defaults in
            let phone = UUID()
            for next in [UUID(), nil] as [UUID?] {
                let learning = SignalLearning(defaults: defaults)
                use(learning, seconds: 0...10)
                learning.save()
                learning.dismiss(RangeSuggestion(suggestedLock: -66, suggestedUnlock: -60))
                learning.phoneWillChange(from: phone, to: phone)
                #expect(learning.learned.activeSeconds == 10)
                learning.phoneWillChange(from: phone, to: next)
                #expect(learning.learned == LearnedSignal())
                #expect(learning.dismissed == nil)
                learning.save()
                #expect(defaults.data(forKey: SignalLearning.learnedKey) == nil)
                #expect(defaults.data(forKey: SignalLearning.dismissedKey) == nil)
            }
        }
    }
}
