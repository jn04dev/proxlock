import Foundation
import Testing
@testable import ProxLockCore

@Suite("Learned signal and suggested limits")
struct RangeSuggestionTests {
    private static let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    /// Readings spread evenly from -58 to -38.
    private static let desk = Dictionary(uniqueKeysWithValues: (-58 ... -38).map { ($0, 200) })

    private static func suggest(
        _ counts: [Int: Int] = desk, seconds: TimeInterval = 10_800, lock: Int = -75, unlock: Int = -65,
        dismissed: RangeSuggestion? = nil
    ) -> RangeSuggestion? {
        RangeSuggestionEstimator.suggest(
            histogram: counts, totalActiveSeconds: seconds, currentLock: lock, currentUnlock: unlock, dismissed: dismissed
        )
    }

    @Test("Suggests limits just below the signal at the desk")
    func suggestsBelowDesk() {
        #expect(Self.suggest() == RangeSuggestion(suggestedLock: -66, suggestedUnlock: -60))
    }

    @Test("Says nothing before three hours of use and enough readings")
    func minimumData() {
        #expect(Self.suggest(seconds: 10_799) == nil)
        #expect(Self.suggest([-50: 1_799]) == nil)
        #expect(Self.suggest([-50: 1_800]) != nil)
        #expect(Self.suggest([:]) == nil)
        #expect(Self.suggest([-20: 5_000, -120: 5_000]) == nil) // outside the range
    }

    @Test("Never suggests a weaker limit, for any desk signal and any limits")
    func neverWeakens() {
        var suggestions = 0
        for center in stride(from: -100, through: -35, by: 3) {
            for spread in [0, 4, 15] {
                let counts = Dictionary(uniqueKeysWithValues: (center - spread ... center + spread).map { ($0, 3_000) })
                for lock in ProxLockConfig.lockThresholdRange {
                    for unlock in ProxLockConfig.unlockThresholdRange where unlock >= lock + 5 {
                        guard let result = Self.suggest(counts, lock: lock, unlock: unlock) else { continue }
                        suggestions += 1
                        let isStronger = result.suggestedUnlock >= unlock && result.suggestedLock >= lock
                            && (result.suggestedUnlock - unlock >= 3 || result.suggestedLock - lock >= 3)
                        let isValid = result.suggestedUnlock - result.suggestedLock >= 6
                            && result.limits.lock == result.suggestedLock && result.limits.unlock == result.suggestedUnlock
                        if !isStronger || !isValid {
                            Issue.record("center \(center), spread \(spread), \(lock)/\(unlock): \(result)")
                        }
                    }
                }
            }
        }
        #expect(suggestions > 1_000)
    }

    @Test("Small changes are not suggested, and a dismissed suggestion stays away until it really changes")
    func quiet() throws {
        #expect(Self.suggest(lock: -68, unlock: -62) == nil)
        #expect(Self.suggest(lock: -69, unlock: -62) != nil)
        let dismissed = try #require(Self.suggest())
        #expect(Self.suggest(dismissed: dismissed) == nil)
        #expect(Self.suggest(dismissed: RangeSuggestion(suggestedLock: -68, suggestedUnlock: -62)) == nil)
        #expect(Self.suggest(dismissed: RangeSuggestion(suggestedLock: -69, suggestedUnlock: -63)) == dismissed)
    }

    // MARK: Learning

    private static func snapshot(
        _ state: ProxLockState = .presentUnlocked, rssi: Int? = -50, sampledAt: Date = now,
        bluetooth: BluetoothPowerState = .poweredOn, phone: UUID? = UUID()
    ) -> ProxLockSnapshot {
        ProxLockSnapshot(
            state: state, rawRssi: rssi, smoothedRssi: rssi.map { Double($0) }, lastValidSampleAt: sampledAt,
            bluetoothState: bluetooth, scanMode: .active, manualLockAwaitingDeparture: false,
            requireDepartureBeforeNextUnlock: false, consecutiveUnconfirmedUnlockAttempts: 0,
            isAutoUnlockLockedOut: false, isActivitySuppressed: true, config: ProxLockConfig(selectedDeviceID: phone)
        )
    }

    private static func learns(
        _ snapshot: ProxLockSnapshot, session: ScreenSessionState = .unlocked, asleep: Bool = false, idle: TimeInterval = 1
    ) -> Bool {
        var learner = SignalLearner()
        let added = learner.observe(snapshot, sessionState: session, isDisplayAsleep: asleep, userIdleSeconds: idle, at: now)
        #expect(added == !learner.learned.counts.isEmpty)
        return added
    }

    @Test("Learns only while someone uses the unlocked Mac and the chosen iPhone is heard")
    func onlyWhileInUse() {
        #expect(Self.learns(Self.snapshot()))
        #expect(Self.learns(Self.snapshot(.scanning)))
        for session in [ScreenSessionState.locked, .offConsole, .unknown] {
            #expect(!Self.learns(Self.snapshot(), session: session))
        }
        #expect(!Self.learns(Self.snapshot(), asleep: true))
        #expect(!Self.learns(Self.snapshot(), idle: 5))
        #expect(!Self.learns(Self.snapshot(phone: nil)))
        #expect(!Self.learns(Self.snapshot(bluetooth: .poweredOff)))
        #expect(!Self.learns(Self.snapshot(.paused(until: nil))))
        #expect(!Self.learns(Self.snapshot(.lockedByProxLock)))
        #expect(!Self.learns(Self.snapshot(rssi: nil)))
        #expect(!Self.learns(Self.snapshot(rssi: -34)))
        #expect(!Self.learns(Self.snapshot(rssi: -101)))
        #expect(!Self.learns(Self.snapshot(sampledAt: Self.now.addingTimeInterval(-5))))
    }

    @Test("Counts each reading once, and only the seconds in use")
    func countsOnce() {
        var learner = SignalLearner()
        func tick(_ second: Int, idle: TimeInterval = 1) {
            let now = Self.now.addingTimeInterval(TimeInterval(second))
            let sampledAt = Self.now.addingTimeInterval(TimeInterval(second / 2 * 2)) // every 2 seconds
            learner.observe(
                Self.snapshot(sampledAt: sampledAt), sessionState: .unlocked, isDisplayAsleep: false,
                userIdleSeconds: idle, at: now
            )
        }
        for second in 0...10 { tick(second) }
        #expect(learner.learned.counts == [-50: 6])
        #expect(learner.learned.activeSeconds == 10)
        for second in 11...60 { tick(second, idle: 30) }
        #expect(learner.learned.activeSeconds == 10)
        for second in 61...64 { tick(second) }
        #expect(learner.learned.activeSeconds == 13)
        tick(600) // the Mac slept in between
        #expect(learner.learned.activeSeconds == 13)
        learner.reset()
        #expect(learner.learned == LearnedSignal())
    }

    @Test("Saves nothing but counts and one total")
    func privacy() throws {
        let data = try JSONEncoder().encode(LearnedSignal(counts: [-50: 7, -61: 2], activeSeconds: 18))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["counts", "activeSeconds"])
        #expect(object["counts"] as? [String: Int] == ["-50": 7, "-61": 2])
        #expect(object["activeSeconds"] as? Double == 18)

        let broken = Data(#"{"counts": {"-50": 9223372036854775807, "-51": -4, "12": 5}, "activeSeconds": -3}"#.utf8)
        let loaded = try JSONDecoder().decode(LearnedSignal.self, from: broken)
        #expect(loaded == LearnedSignal(counts: [-50: 10_000_000]))
    }

    @Test("Old habits fade after about 40 hours, without losing the suggestion")
    func halving() {
        var learned = LearnedSignal(counts: [-50: 70_001, -80: 1], activeSeconds: LearnedSignal.secondsBeforeHalving - 1)
        learned.addActiveTime(1)
        #expect(learned.counts == [-50: 35_000])
        #expect(learned.activeSeconds == LearnedSignal.secondsBeforeHalving / 2)
        #expect(learned.activeSeconds >= RangeSuggestionEstimator.minimumActiveSeconds)
    }
}
