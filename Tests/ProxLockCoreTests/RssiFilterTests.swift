import Foundation
import Testing
@testable import ProxLockCore

@Suite("RssiFilter")
struct RssiFilterTests {
    @Test("EMA smoothing computes expected running average")
    func emaSmoothingComputation() {
        var filter = RssiFilter(alpha: 0.5)
        let t0 = Date(timeIntervalSince1970: 1_000)

        let ok1 = filter.ingest(rawRssi: -60, at: t0)
        #expect(ok1)
        #expect(filter.rawRssi == -60)
        #expect(abs((filter.smoothedRssi ?? 0) - (-60.0)) < 0.0001)
        #expect(filter.sampleCount == 1)

        let ok2 = filter.ingest(rawRssi: -80, at: t0.addingTimeInterval(1))
        #expect(ok2)
        #expect(filter.rawRssi == -80)
        #expect(abs((filter.smoothedRssi ?? 0) - (-70.0)) < 0.0001)
        #expect(filter.sampleCount == 2)

        let ok3 = filter.ingest(rawRssi: -80, at: t0.addingTimeInterval(2))
        #expect(ok3)
        #expect(abs((filter.smoothedRssi ?? 0) - (-75.0)) < 0.0001)
        #expect(filter.sampleCount == 3)
    }

    @Test("Rejects 127 sentinel and out-of-range spikes")
    func rejects127AndOutOfRangeSpikes() {
        var filter = RssiFilter(alpha: 0.35)
        let t0 = Date(timeIntervalSince1970: 1_000)

        let ok = filter.ingest(rawRssi: -62, at: t0)
        let r1 = filter.ingest(rawRssi: 127, at: t0.addingTimeInterval(1))
        let r2 = filter.ingest(rawRssi: 1, at: t0.addingTimeInterval(2))
        let r3 = filter.ingest(rawRssi: -121, at: t0.addingTimeInterval(3))
        let r4 = filter.ingest(rawRssi: -999, at: t0.addingTimeInterval(4))

        #expect(ok)
        #expect(!r1)
        #expect(!r2)
        #expect(!r3)
        #expect(!r4)
        #expect(filter.rawRssi == -62)
        #expect(abs((filter.smoothedRssi ?? 0) - (-62.0)) < 0.0001)
        #expect(filter.lastValidSampleAt == t0)
        #expect(filter.sampleCount == 1)
    }

    @Test("Accepts boundary valid values 0 and -120")
    func acceptsBoundaryValidValues() {
        var filter = RssiFilter(alpha: 1.0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        let ok1 = filter.ingest(rawRssi: 0, at: t0)
        #expect(ok1)
        #expect(filter.smoothedRssi == 0.0)
        let ok2 = filter.ingest(rawRssi: -120, at: t0.addingTimeInterval(1))
        #expect(ok2)
        #expect(filter.smoothedRssi == -120.0)
    }

    @Test("Rejects out-of-order timestamps")
    func rejectsOutOfOrderTimestamps() {
        var filter = RssiFilter(alpha: 0.5)
        let t1 = Date(timeIntervalSince1970: 1_010)
        let t0 = Date(timeIntervalSince1970: 1_000)

        let ok1 = filter.ingest(rawRssi: -60, at: t1)
        let ok2 = filter.ingest(rawRssi: -90, at: t0)
        #expect(ok1)
        #expect(!ok2)
        #expect(filter.rawRssi == -60)
        #expect(filter.smoothedRssi == -60.0)
    }

    @Test("Tracks signal loss timeout and resets cleanly")
    func signalLossTimeoutAndReset() {
        var filter = RssiFilter(alpha: 0.35)
        let t0 = Date(timeIntervalSince1970: 1_000)

        #expect(!filter.isSignalLost(at: t0.addingTimeInterval(14.9), timeout: 15, referenceTime: t0))
        #expect(filter.isSignalLost(at: t0.addingTimeInterval(15.0), timeout: 15, referenceTime: t0))

        filter.ingest(rawRssi: -65, at: t0.addingTimeInterval(10))
        #expect(!filter.isSignalLost(at: t0.addingTimeInterval(24.9), timeout: 15, referenceTime: t0))
        #expect(filter.isSignalLost(at: t0.addingTimeInterval(25.0), timeout: 15, referenceTime: t0))

        filter.reset()
        #expect(filter.rawRssi == nil)
        #expect(filter.smoothedRssi == nil)
        #expect(filter.lastValidSampleAt == nil)
        #expect(filter.sampleCount == 0)
    }
}
