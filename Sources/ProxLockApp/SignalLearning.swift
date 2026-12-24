import Foundation
import ProxLockCore

/// Keeps the learned signal counts in `UserDefaults` on this Mac, with no times and no device.
@MainActor
final class SignalLearning {
    static let learnedKey = "com.jn04dev.proxlock.learnedSignal.v1"
    static let dismissedKey = "com.jn04dev.proxlock.dismissedSuggestion.v1"
    private static let saveInterval: TimeInterval = 60

    private let defaults: UserDefaults
    private var learner: SignalLearner
    private(set) var dismissed: RangeSuggestion?
    private var lastSavedAt: Date?
    private var hasUnsavedChanges = false

    var learned: LearnedSignal { learner.learned }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func load<Value: Decodable>(_ type: Value.Type, _ key: String) -> Value? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        learner = SignalLearner(learned: load(LearnedSignal.self, Self.learnedKey) ?? LearnedSignal())
        dismissed = load(RangeSuggestion.self, Self.dismissedKey)
    }

    /// Called every second. Saves about once a minute.
    func observe(
        _ snapshot: ProxLockSnapshot,
        sessionState: ScreenSessionState,
        isDisplayAsleep: Bool,
        userIdleSeconds: TimeInterval,
        at now: Date
    ) {
        guard learner.observe(
            snapshot, sessionState: sessionState, isDisplayAsleep: isDisplayAsleep,
            userIdleSeconds: userIdleSeconds, at: now
        ) else { return }
        hasUnsavedChanges = true
        let last = lastSavedAt ?? now
        lastSavedAt = last
        if !(0..<Self.saveInterval).contains(now.timeIntervalSince(last)) {
            save()
            lastSavedAt = now
        }
    }

    func save() {
        guard hasUnsavedChanges, let data = try? JSONEncoder().encode(learner.learned) else { return }
        defaults.set(data, forKey: Self.learnedKey)
        hasUnsavedChanges = false
    }

    func dismiss(_ suggestion: RangeSuggestion) {
        dismissed = suggestion
        defaults.set(try? JSONEncoder().encode(suggestion), forKey: Self.dismissedKey)
    }

    /// Another iPhone has another signal, so nothing learned carries over.
    func phoneWillChange(from old: UUID?, to new: UUID?) {
        if old != new { reset() }
    }

    func reset() {
        learner.reset()
        dismissed = nil
        hasUnsavedChanges = false
        defaults.removeObject(forKey: Self.learnedKey)
        defaults.removeObject(forKey: Self.dismissedKey)
    }
}
