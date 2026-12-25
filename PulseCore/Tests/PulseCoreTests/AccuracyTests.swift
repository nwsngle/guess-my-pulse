import XCTest
@testable import PulseCore

final class AccuracyTests: XCTestCase {
    let rates: [Double] = [45, 60, 75, 90, 120, 150, 180]

    func testCleanSignalWithinTwoBPM() {
        for bpm in rates {
            for seed in 1...5 {
                let out = simulate(SyntheticPulse(bpm: bpm, noise: 0.0003, seed: seed).samples(seconds: 45))
                guard let r = out.result else { XCTFail("no result at \(bpm) seed \(seed): \(String(describing: out.last.lastRejection))"); continue }
                XCTAssertLessThanOrEqual(abs(Double(r.bpm) - bpm), 2, "at \(bpm)")
                XCTAssertLessThan(out.secondsUsed, 33, "clean signal should take about 30 s")
            }
        }
    }

    func testModerateNoiseAndDriftWithinThreeBPMOrNoResult() {
        var rejected = 0, total = 0, worst = 0.0
        for bpm in rates {
            var missing = 0
            for seed in 1...10 {
                let s = SyntheticPulse(bpm: bpm, noise: 0.004, drift: 0.02, variability: 0.03, jitter: 0.2, dropRate: 0.01, seed: seed)
                let out = simulate(s.samples(seconds: 45))
                total += 1
                if let r = out.result {
                    worst = max(worst, abs(Double(r.bpm) - bpm))
                    XCTAssertLessThanOrEqual(abs(Double(r.bpm) - bpm), 3, "at \(bpm) seed \(seed)")
                } else { rejected += 1; missing += 1 }
            }
            print("REPORT moderate noise \(Int(bpm)) BPM: \(missing)/10 without result")
        }
        print("REPORT moderate noise total: \(rejected)/\(total) without result, worst error \(worst) BPM")
    }

    func testLiveNumberStaysCloseToTruth() {
        for bpm in rates {
            let out = simulate(SyntheticPulse(bpm: bpm, noise: 0.002, drift: 0.01, variability: 0.02, seed: 3).samples(seconds: 45))
            XCTAssertFalse(out.liveNumbers.isEmpty, "at \(bpm)")
            for live in out.liveNumbers { XCTAssertLessThanOrEqual(abs(Double(live) - bpm), 6, "at \(bpm)") }
        }
    }

    func testStrongSecondHarmonicNeverDoubles() {
        var given = 0, total = 0
        for bpm in [50.0, 60, 70, 85, 100] {
            for second in [0.5, 1, 1.5, 2, 3, 4, 5, 6] {
                for seed in 1...3 {
                    let s = SyntheticPulse(bpm: bpm, shape: .harmonics(first: 0.3, second: 0.3 * second), noise: 0.0005, seed: seed)
                    let out = simulate(s.samples(seconds: 45))
                    total += 1
                    if let r = out.result {
                        given += 1
                        XCTAssertLessThanOrEqual(abs(Double(r.bpm) - bpm), 3, "\(bpm) harmonic x\(second) gave \(r.bpm)")
                    }
                    XCTAssertFalse(out.liveNumbers.contains { Double($0) > bpm * 1.5 }, "live number doubled at \(bpm) x\(second)")
                }
            }
        }
        print("REPORT second harmonic: \(given)/\(total) gave a correct number, the rest gave none")
    }

    func testPureNoiseGivesNoNumber() {
        var live = 0
        for seed in 1...150 {
            let out = simulate(SyntheticPulse(bpm: nil, noise: 0.004, drift: seed % 2 == 0 ? 0.02 : 0, seed: seed).samples(seconds: 45))
            XCTAssertNil(out.result, "seed \(seed)")
            if !out.liveNumbers.isEmpty { live += 1 }
        }
        print("REPORT pure noise: 0 results expected; sessions with a live number: \(live)/150")
        XCTAssertEqual(live, 0)
    }

    func testRandomMovementGivesNoNumber() {
        // Low-frequency wandering, the kind a moving finger creates inside the pulse band.
        var live = 0
        for seed in 1...100 {
            var rng = SeededRandom(seed), level = 0.0, speed = 0.0
            let samples = (0..<1350).map { i -> FrameSample in
                speed = 0.9 * speed + 0.0012 * rng.gauss()
                level = 0.97 * level + speed
                let k = 1 + level
                return SyntheticPulse.frame(Double(i) / 30, red: 190 * k, green: 36 * k, blue: 14 * k)
            }
            let out = simulate(samples)
            XCTAssertNil(out.result, "seed \(seed)")
            if !out.liveNumbers.isEmpty { live += 1 }
        }
        print("REPORT random movement: sessions with a live number: \(live)/100")
        XCTAssertLessThanOrEqual(live, 5)
    }

    func testConstantSignalGivesNoNumberAndNoWave() {
        let out = simulate((0..<1350).map { SyntheticPulse.frame(Double($0) / 30, red: 190, green: 36, blue: 14) })
        XCTAssertNil(out.result)
        XCTAssertTrue(out.liveNumbers.isEmpty)
        XCTAssertFalse(out.drewWave)
        XCTAssertEqual(out.last.phase, .weakSignal)
    }

    func testUnevenTimestampsAndDroppedFrames() {
        for bpm in rates {
            for seed in 1...5 {
                let s = SyntheticPulse(bpm: bpm, noise: 0.0005, jitter: 0.6, dropRate: 0.08, seed: seed)
                let out = simulate(s.samples(seconds: 45))
                guard let r = out.result else { XCTFail("no result at \(bpm)"); continue }
                XCTAssertLessThanOrEqual(abs(Double(r.bpm) - bpm), 2, "at \(bpm)")
            }
        }
    }

    func testOtherFrameRatesUseRealTime() {
        for fps in [24.0, 25, 60] {
            let out = simulate(SyntheticPulse(bpm: 75, noise: 0.0005, fps: fps).samples(seconds: 45))
            XCTAssertEqual(Double(out.result?.bpm ?? 0), 75, accuracy: 2, "at \(fps) fps")
        }
        XCTAssertNil(simulate(SyntheticPulse(bpm: 75, fps: 10).samples(seconds: 45)).result, "10 fps is too slow")
    }

    func testOnlyGreenUsableWhenRedIsClipped() {
        let clipped = SyntheticPulse(bpm: 66, noise: 0.0005).samples(seconds: 45).map { s -> FrameSample in
            var s = s
            s.regions = s.regions.map { RegionStats(red: 255, green: $0.green, blue: $0.blue, redClipped: 1) }
            return s
        }
        let r = simulate(clipped).result
        XCTAssertEqual(Double(r?.bpm ?? 0), 66, accuracy: 2)
        XCTAssertNotEqual(r?.source.channel, .red)
    }
}
