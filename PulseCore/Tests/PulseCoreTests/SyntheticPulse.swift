import Foundation
@testable import PulseCore

/// Repeatable random numbers so a failing test can be replayed.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0x9E3779B97F4A7C15 &+ 0xD1B54A32D192ED03 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double.random(in: 0..<1, using: &self) }
    mutating func gauss() -> Double { (-2 * log(max(unit(), 1e-12))).squareRoot() * cos(2 * .pi * unit()) }
}

/// Artificial fingertip video averages. Lives only in the test target; the app cannot reach it.
struct SyntheticPulse {
    enum Shape { case fingertip, harmonics(first: Double, second: Double) }

    var bpm: Double? = 72
    var shape = Shape.fingertip
    /// Relative size of the green pulse wave.
    var amplitude = 0.012
    /// Random error of each region average, relative to brightness.
    var noise = 0.0
    /// Slow drift, relative to brightness.
    var drift = 0.0
    /// Beat-to-beat variation as a fraction of the interval.
    var variability = 0.0
    var fps = 30.0
    /// Random timestamp shift as a fraction of the frame interval.
    var jitter = 0.0
    var dropRate = 0.0
    var seed = 1

    func samples(seconds: Double, startAt: Double = 100) -> [FrameSample] {
        var rng = SeededRandom(seed)
        var beats: [Double] = []
        if let bpm {
            var t = -2.0 + rng.unit() * 60 / bpm
            while t < seconds + 3 { beats.append(t); t += 60 / bpm * (1 + variability * rng.gauss()) }
        }
        let driftPhase = rng.unit() * 2 * .pi
        var out: [FrameSample] = []
        for i in 0..<Int(seconds * fps) {
            let t = (Double(i) + jitter * (rng.unit() - 0.5)) / fps
            let wave = pulse(at: t, beats: beats)
            let slow = drift * (sin(2 * .pi * 0.08 * t + driftPhase) + 0.5 * sin(2 * .pi * 0.23 * t))
            let dropped = rng.unit() < dropRate
            var regions: [RegionStats] = []
            for region in FrameRegion.allCases {
                let light = [1.0, 1.05, 0.8, 1.2, 0.75, 0.95][region.rawValue]
                func level(_ base: Double, _ share: Double) -> Double {
                    base * light * (1 - amplitude * share * wave + slow + noise * rng.gauss())
                }
                regions.append(RegionStats(red: min(level(190, 0.4), 255), green: level(36, 1), blue: level(14, 0.7)))
            }
            if !dropped { out.append(FrameSample(time: startAt + t, regions: regions)) }
        }
        return out
    }

    private func pulse(at t: Double, beats: [Double]) -> Double {
        guard let i = beats.lastIndex(where: { $0 <= t }), i + 1 < beats.count else { return 0 }
        let phase = (t - beats[i]) / (beats[i + 1] - beats[i])
        switch shape {
        case .harmonics(let a, let b):
            return a * cos(2 * .pi * phase) + b * cos(4 * .pi * phase + 0.6)
        case .fingertip:
            // Fast rise, slower fall and the small second wave seen in fingertip recordings.
            func bump(_ c: Double, _ w: Double) -> Double {
                (-1...1).reduce(0) { $0 + exp(-pow((phase - c + Double($1)) / w, 2) / 2) }
            }
            return bump(0.22, 0.085) + 0.38 * bump(0.52, 0.12) - 0.35
        }
    }

    // MARK: Frames without a finger

    static func frame(_ time: Double, red: Double, green: Double, blue: Double, clipped: Double = 0,
                      texture: Double = 0.01, lens: Lens = .wide) -> FrameSample {
        FrameSample(time: time, lens: lens, regions: FrameRegion.allCases.map { _ in
            RegionStats(red: red, green: green, blue: blue, redClipped: clipped, greenClipped: clipped,
                        blueClipped: clipped, texture: texture)
        })
    }
}

struct RunOutcome {
    var result: PulseResult?
    var last = EngineSnapshot()
    var secondsUsed = 0.0
    var liveNumbers: [Int] = []
    var drewWave = false
    var snapshots: [EngineSnapshot] = []
}

/// Feeds samples through the real engine the way the camera does, with the 45 second limit.
func simulate(_ samples: [FrameSample], config: PulseConfig = PulseConfig(), keep: Bool = false) -> RunOutcome {
    let engine = MeasurementEngine(config: config)
    var out = RunOutcome()
    guard let start = samples.first?.time else { return out }
    for s in samples where s.time - start < config.maxFlashSeconds {
        let snap = engine.process(s)
        out.last = snap
        if keep { out.snapshots.append(snap) }
        out.secondsUsed = s.time - start
        if let live = snap.liveBPM { out.liveNumbers.append(live) }
        if !snap.waveform.isEmpty { out.drewWave = true }
        if case .finished(let r) = snap.phase { out.result = r; break }
    }
    return out
}
