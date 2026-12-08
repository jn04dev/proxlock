import Foundation

public struct RssiFilter: Equatable, Sendable {
    public static let validRange: ClosedRange<Int> = -120 ... 0
    public static let invalidSentinel: Int = 127

    public private(set) var alpha: Double
    public private(set) var rawRssi: Int?
    public private(set) var smoothedRssi: Double?
    public private(set) var lastValidSampleAt: Date?
    public private(set) var sampleCount: Int

    public init(alpha: Double = 0.35) {
        self.alpha = min(max(alpha, ProxLockConfig.emaAlphaRange.lowerBound), ProxLockConfig.emaAlphaRange.upperBound)
        self.rawRssi = nil
        self.smoothedRssi = nil
        self.lastValidSampleAt = nil
        self.sampleCount = 0
    }

    public static func isValidSample(_ rssi: Int) -> Bool {
        rssi != invalidSentinel && validRange.contains(rssi)
    }

    @discardableResult
    public mutating func ingest(rawRssi value: Int, at timestamp: Date) -> Bool {
        guard Self.isValidSample(value) else {
            return false
        }

        // Ignore out-of-order samples older than the latest valid timestamp.
        if let last = lastValidSampleAt, timestamp < last {
            return false
        }

        self.rawRssi = value
        self.lastValidSampleAt = timestamp
        self.sampleCount += 1

        let sample = Double(value)
        if let previous = smoothedRssi {
            smoothedRssi = (alpha * sample) + ((1.0 - alpha) * previous)
        } else {
            smoothedRssi = sample
        }
        return true
    }

    public mutating func updateAlpha(_ newAlpha: Double) {
        alpha = min(max(newAlpha, ProxLockConfig.emaAlphaRange.lowerBound), ProxLockConfig.emaAlphaRange.upperBound)
    }

    public mutating func reset() {
        rawRssi = nil
        smoothedRssi = nil
        lastValidSampleAt = nil
        sampleCount = 0
    }

    public func isSignalLost(at now: Date, timeout: TimeInterval, referenceTime: Date?) -> Bool {
        if let last = lastValidSampleAt {
            return now.timeIntervalSince(last) >= timeout
        }
        if let ref = referenceTime {
            return now.timeIntervalSince(ref) >= timeout
        }
        return false
    }
}
