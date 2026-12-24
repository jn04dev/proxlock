import Foundation

public struct RangeSuggestion: Codable, Equatable, Sendable {
    public let suggestedLock: Int
    public let suggestedUnlock: Int

    public init(suggestedLock: Int, suggestedUnlock: Int) {
        self.suggestedLock = suggestedLock
        self.suggestedUnlock = suggestedUnlock
    }

    public var limits: ProxLockLimits {
        ProxLockLimits(lock: suggestedLock, unlock: suggestedUnlock)
    }

    func isClose(to other: RangeSuggestion) -> Bool {
        abs(suggestedLock - other.suggestedLock) < RangeSuggestionEstimator.minimumChange
            && abs(suggestedUnlock - other.suggestedUnlock) < RangeSuggestionEstimator.minimumChange
    }
}

/// Suggests limits just below the signal the iPhone usually has while someone uses this Mac.
public enum RangeSuggestionEstimator {
    public static let minimumActiveSeconds: TimeInterval = 3 * 60 * 60
    public static let minimumSamples = 1_800
    /// A smaller change is not worth asking about.
    public static let minimumChange = 3
    /// Unlock sits this far below the weakest 5% of readings at the desk.
    static let unlockMargin = 3
    /// Lock sits this far below the weakest 1%, within `gapRange` of the unlock limit.
    static let lockMargin = 6
    static let gapRange: ClosedRange<Int> = 6 ... 10

    /// Only ever tightens: neither limit is suggested below the current one, so the Mac never unlocks
    /// from further away than it does now.
    ///
    /// - Parameter dismissed: The last suggestion that was turned down. Nearly the same one stays quiet.
    public static func suggest(
        histogram: [Int: Int],
        totalActiveSeconds: TimeInterval,
        currentLock: Int,
        currentUnlock: Int,
        dismissed: RangeSuggestion? = nil
    ) -> RangeSuggestion? {
        let buckets = histogram
            .filter { LearnedSignal.dbmRange.contains($0.key) && $0.value > 0 }
            .sorted { $0.key < $1.key }
        let samples = buckets.reduce(0) { $0 + $1.value }
        guard totalActiveSeconds >= minimumActiveSeconds, samples >= minimumSamples else { return nil }

        let deskUnlock = percentile(0.05, of: buckets, samples: samples) - unlockMargin
        let deskLock = percentile(0.01, of: buckets, samples: samples) - lockMargin
        let gap = min(max(deskUnlock - deskLock, gapRange.lowerBound), gapRange.upperBound)
        let desk = ProxLockLimits(lock: deskUnlock - gap, unlock: deskUnlock)

        let suggestion = RangeSuggestion(
            suggestedLock: max(desk.lock, currentLock),
            suggestedUnlock: max(desk.unlock, currentUnlock)
        )
        guard suggestion.suggestedLock - currentLock >= minimumChange
                || suggestion.suggestedUnlock - currentUnlock >= minimumChange else { return nil }
        if let dismissed, suggestion.isClose(to: dismissed) { return nil }
        return suggestion
    }

    private static func percentile(_ share: Double, of buckets: [(key: Int, value: Int)], samples: Int) -> Int {
        let target = max(1, Int((Double(samples) * share).rounded(.up)))
        var seen = 0
        for bucket in buckets {
            seen += bucket.value
            if seen >= target { return bucket.key }
        }
        return buckets.last?.key ?? LearnedSignal.dbmRange.lowerBound
    }
}
