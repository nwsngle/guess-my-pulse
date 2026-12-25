import XCTest
@testable import PulseCore

final class EngineTests: XCTestCase {
    private func noFinger(_ t: Double) -> FrameSample { SyntheticPulse.frame(t, red: 120, green: 115, blue: 105, texture: 0.05) }

    func testFramesWithoutFingerNeverMeasure() {
        let cases: [(String, ContactVerdict, (Double) -> FrameSample)] = [
            ("room", .noFinger, { SyntheticPulse.frame($0, red: 120, green: 115, blue: 105, texture: 0.05) }),
            ("white, all channels clipped", .saturated, { SyntheticPulse.frame($0, red: 255, green: 255, blue: 255, clipped: 1) }),
            ("dark", .tooDark, { SyntheticPulse.frame($0, red: 8, green: 4, blue: 4) }),
            ("red patterned cloth", .noFinger, { SyntheticPulse.frame($0, red: 180, green: 40, blue: 40, texture: 0.3) }),
        ]
        for (name, verdict, make) in cases {
            let out = simulate((0..<1350).map { make(Double($0) / 30) })
            XCTAssertNil(out.result, name)
            XCTAssertEqual(out.last.contact, verdict, name)
            XCTAssertEqual(out.last.phase, .waitingForFinger, name)
            XCTAssertEqual(out.last.cleanSeconds, 0, name)
            XCTAssertTrue(out.liveNumbers.isEmpty, name)
            XCTAssertFalse(out.drewWave, name)
        }
    }

    func testHalfCoveredLensIsPartial() {
        var f = SyntheticPulse.frame(0, red: 190, green: 36, blue: 14)
        let room = RegionStats(red: 120, green: 115, blue: 105)
        f.regions[FrameRegion.topLeft.rawValue] = room
        f.regions[FrameRegion.bottomLeft.rawValue] = room
        XCTAssertEqual(FingerDetector().classify(f), .partial)
    }

    func testDifferentFingerBrightnessIsContact() {
        for (r, g, b) in [(250.0, 90.0, 60.0), (190, 36, 14), (90, 12, 8), (45, 5, 4)] {
            XCTAssertEqual(FingerDetector().classify(SyntheticPulse.frame(0, red: r, green: g, blue: b)), .contact, "\(r) \(g) \(b)")
        }
    }

    func testSettlingSamplesAreNotCounted() {
        let out = simulate(SyntheticPulse(bpm: 72, noise: 0.0003).samples(seconds: 45), keep: true)
        let first = out.snapshots.first { $0.phase == .settling }
        let lock = out.snapshots.first { $0.wantsCameraLock }
        XCTAssertEqual(first?.cleanSeconds, 0)
        XCTAssertEqual(lock?.phase, .settling, "exposure must lock before counting starts")
        for s in out.snapshots where s.phase == .settling || s.phase == .waitingForFinger {
            XCTAssertEqual(s.cleanSeconds, 0); XCTAssertNil(s.liveBPM); XCTAssertTrue(s.waveform.isEmpty)
        }
        XCTAssertGreaterThanOrEqual(out.result?.validSeconds ?? 0, 28)
        XCTAssertGreaterThanOrEqual(out.secondsUsed, 30, "2 s settling + 28 s clean")
    }

    func testLiftingFingerResetsEverything() {
        let engine = MeasurementEngine()
        var snap = EngineSnapshot()
        let pulse = SyntheticPulse(bpm: 72, noise: 0.0003).samples(seconds: 60, startAt: 0)
        for s in pulse where s.time < 15 { snap = engine.process(s) }
        XCTAssertGreaterThan(snap.cleanSeconds, 5)
        XCTAssertNotNil(snap.liveBPM)
        for i in 0..<12 { snap = engine.process(noFinger(15 + Double(i) / 30)) }
        XCTAssertEqual(snap.phase, .waitingForFinger)
        XCTAssertEqual(snap.cleanSeconds, 0)
        XCTAssertNil(snap.liveBPM)
        XCTAssertFalse(snap.wantsCameraLock)
        XCTAssertTrue(snap.waveform.isEmpty)
        // Contact again starts from settling and needs the full 28 seconds.
        var sawSettling = false, finishedAt: Double?
        for s in pulse where s.time >= 16 && finishedAt == nil {
            snap = engine.process(s)
            if snap.phase == .settling { sawSettling = true; XCTAssertEqual(snap.cleanSeconds, 0) }
            if case .finished = snap.phase { finishedAt = s.time }
        }
        XCTAssertTrue(sawSettling)
        XCTAssertGreaterThanOrEqual(finishedAt ?? 0, 16 + 30)
    }

    func testShortDisturbancePausesProgressAndSplitsRecording() {
        let clean = SyntheticPulse(bpm: 70, noise: 0.0003).samples(seconds: 45, startAt: 0)
        var rng = SeededRandom(5)
        let disturbed = clean.map { s -> FrameSample in
            guard s.time > 14, s.time < 15.5 else { return s }
            let k = 1 + 0.12 * rng.gauss()
            var s = s
            s.regions = s.regions.map { RegionStats(red: $0.red * k, green: $0.green * k, blue: $0.blue * k) }
            return s
        }
        let out = simulate(disturbed, keep: true)
        XCTAssertTrue(out.snapshots.contains { $0.phase == .weakSignal && $0.cleanSeconds > 5 }, "progress is kept but paused")
        for s in out.snapshots where s.phase == .weakSignal { XCTAssertNil(s.liveBPM); XCTAssertTrue(s.waveform.isEmpty) }
        XCTAssertEqual(Double(out.result?.bpm ?? 0), 70, accuracy: 2)
        XCTAssertGreaterThan(out.secondsUsed, 31)
    }

    func testIntervalsAreNotTakenAcrossAGap() {
        // 1.4 s without frames in the middle. Joining the parts would create a false long interval.
        let s = SyntheticPulse(bpm: 80, noise: 0.0003).samples(seconds: 45, startAt: 0).filter { $0.time < 14 || $0.time > 15.4 }
        let out = simulate(s)
        XCTAssertEqual(Double(out.result?.bpm ?? 0), 80, accuracy: 2)
    }

    func testLongGapInsideAWindowIsRefused() {
        var r = Recording()
        for s in SyntheticPulse(bpm: 80).samples(seconds: 9, startAt: 0) where s.time < 4 || s.time > 4.4 {
            r.append(time: s.time, values: SignalSource.all.map { s[$0.region].mean($0.channel) })
        }
        XCTAssertNil(PulseEstimator().estimate(r, source: SignalSource.all[1]).bpm)
    }

    func testRepeatedAndBackwardTimestampsAreIgnored() {
        var s = SyntheticPulse(bpm: 90, noise: 0.0003).samples(seconds: 45, startAt: 0)
        for i in stride(from: 100, to: s.count, by: 50) { s.insert(s[i - 3], at: i) }
        XCTAssertEqual(Double(simulate(s).result?.bpm ?? 0), 90, accuracy: 2)
    }

    func testSameSignalAlwaysGivesSameAnswer() {
        let s = SyntheticPulse(bpm: 77, noise: 0.002, variability: 0.02).samples(seconds: 45)
        let first = simulate(s).result
        _ = simulate(SyntheticPulse(bpm: 150).samples(seconds: 45)) // an earlier measurement must not leak in
        XCTAssertNotNil(first)
        XCTAssertEqual(simulate(s).result, first)
    }

    func testFrameAnalyzerReadsBGRAAndRegions() {
        let w = 64, h = 48, row = w * 4 + 16
        var px = [UInt8](repeating: 0, count: row * h)
        for y in 0..<h { for x in 0..<w {
            let i = y * row + x * 4
            px[i] = 10; px[i + 1] = 40; px[i + 2] = x < w / 2 ? 100 : 255; px[i + 3] = 255
        } }
        let f = px.withUnsafeBytes { FrameAnalyzer().analyze(bgra: $0.baseAddress!, width: w, height: h, bytesPerRow: row, time: 1, lens: .telephoto) }
        XCTAssertEqual(f[.topLeft].red, 100, accuracy: 0.01)
        XCTAssertEqual(f[.bottomRight].red, 255, accuracy: 0.01)
        XCTAssertEqual(f[.bottomRight].redClipped, 1, accuracy: 0.01)
        XCTAssertEqual(f[.full].red, 177.5, accuracy: 0.01)
        XCTAssertEqual(f[.full].green, 40, accuracy: 0.01)
        XCTAssertEqual(f[.center].blue, 10, accuracy: 0.01)
        XCTAssertEqual(f[.topLeft].texture, 0, accuracy: 0.001)
        XCTAssertEqual(f.lens, .telephoto)
    }

    /// Whole-frame path with 8-bit pixels and sensor noise, as the camera delivers them.
    func testPulseSurvivesEightBitPixels() {
        let w = 160, h = 120
        var rng = SeededRandom(9)
        let noise = (0..<4096).map { _ in rng.gauss() * 2 }
        let analyzer = FrameAnalyzer(pixelStride: 1)
        let engine = MeasurementEngine()
        var px = [UInt8](repeating: 255, count: w * h * 4)
        var result: PulseResult?
        for (n, s) in SyntheticPulse(bpm: 64, amplitude: 0.012).samples(seconds: 40).enumerated() where result == nil {
            let base = s[.full]
            for i in 0..<(w * h) {
                let e = noise[(i &* 7 &+ n &* 131 &+ (i >> 5)) & 4095]
                px[i * 4] = UInt8(max(0, min(255, base.blue + e)))
                px[i * 4 + 1] = UInt8(max(0, min(255, base.green + e)))
                px[i * 4 + 2] = UInt8(max(0, min(255, base.red + e)))
            }
            let f = px.withUnsafeBytes { analyzer.analyze(bgra: $0.baseAddress!, width: w, height: h, bytesPerRow: w * 4, time: s.time, lens: .wide) }
            if case .finished(let r) = engine.process(f).phase { result = r }
        }
        XCTAssertEqual(Double(result?.bpm ?? 0), 64, accuracy: 2)
    }
}
