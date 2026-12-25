import Foundation

public enum Rejection: String, Equatable {
    case notEnoughData = "not_enough_data"
    case lowFrameRate = "low_frame_rate"
    case channelUnusable = "channel_unusable"
    case noPulsation = "no_pulsation"
    case movement = "movement"
    case notPeriodic = "not_periodic"
    case irregularBeats = "irregular_beats"
    case methodsDisagree = "methods_disagree"
    case halfOrDouble = "half_or_double_rate"
    case outOfRange = "out_of_range"
    case inconsistentWindows = "inconsistent_windows"
}

public struct SignalSource: Equatable {
    public var region: FrameRegion
    public var channel: PulseChannel
    public var index: Int { region.rawValue * PulseChannel.allCases.count + channel.rawValue }
    public static let all: [SignalSource] = FrameRegion.allCases.flatMap { r in
        PulseChannel.allCases.map { SignalSource(region: r, channel: $0) }
    }
    public var name: String { "\(region) \(channel.name)" }
}

public struct WindowEstimate: Equatable {
    public var source: SignalSource
    /// nil whenever the window is rejected.
    public var bpm: Double?
    public var peakBPM: Double?
    public var correlationBPM: Double?
    public var quality: Double
    public var beatIntervals: [Double]
    public var rejection: Rejection?
}

public struct PulseResult: Equatable {
    public var bpm: Int
    public var peakBPM: Double
    public var correlationBPM: Double
    public var quality: Double
    public var validSeconds: Double
    public var beatCount: Int
    public var source: SignalSource
}

/// One uninterrupted stretch of samples. A value is NaN when its channel was unusable in that frame.
struct Recording {
    var times: [Double] = []
    var values: [[Double]] = Array(repeating: [], count: SignalSource.all.count)
    var duration: Double { (times.last ?? 0) - (times.first ?? 0) }

    mutating func append(time: Double, values new: [Double]) {
        times.append(time)
        for i in new.indices { values[i].append(new[i]) }
    }
    func slice(from: Double, to: Double) -> Recording {
        let a = times.firstIndex { $0 >= from } ?? times.count
        let b = times.lastIndex { $0 <= to }.map { $0 + 1 } ?? 0
        guard a < b else { return Recording() }
        var r = Recording()
        r.times = Array(times[a..<b])
        r.values = values.map { Array($0[a..<b]) }
        return r
    }
}

public struct PulseEstimator {
    private let config: PulseConfig
    private let filter: BandPass
    private var hz: Double { config.resampleHz }

    public init(config: PulseConfig = PulseConfig()) {
        self.config = config
        filter = BandPass(low: config.bandLowHz, high: config.bandHighHz, hz: config.resampleHz)
    }

    // MARK: One window

    func estimate(_ recording: Recording, source: SignalSource) -> WindowEstimate {
        var out = WindowEstimate(source: source, bpm: nil, peakBPM: nil, correlationBPM: nil,
                                 quality: 0, beatIntervals: [], rejection: nil)
        func reject(_ reason: Rejection) -> WindowEstimate { out.rejection = reason; return out }

        let times = recording.times, raw = recording.values[source.index]
        guard recording.duration >= config.minWindowSeconds - 0.1 else { return reject(.notEnoughData) }
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
        // A long gap must have been split by the caller. Never interpolate across it.
        guard gaps.max()! <= config.maxGapSeconds else { return reject(.notEnoughData) }
        guard SignalMath.median(gaps) <= 1 / config.minMedianFPS else { return reject(.lowFrameRate) }
        guard !raw.contains(where: \.isNaN) else { return reject(.channelUnusable) }

        let even = SignalMath.resample(times: times[...], values: raw[...], hz: hz)
        let unfiltered = SignalMath.normalizedPulse(even)
        let filtered = filter.zeroPhase(unfiltered, pad: Int(2 * hz))
        guard filtered.count > 2 else { return reject(.channelUnusable) }
        let rms = (filtered.reduce(0) { $0 + $1 * $1 } / Double(filtered.count)).squareRoot()
        guard rms >= config.minRelativeAmplitude else { return reject(.noPulsation) }
        guard rms <= config.maxRelativeAmplitude else { return reject(.movement) }

        let y = SignalMath.levelled(filtered, window: Int(3 * hz))

        // Method A: autocorrelation.
        let correlation = correlationRate(y, unfiltered: unfiltered)
        out.correlationBPM = correlation.bpm
        // Method B: median time between beats.
        let beats = peakTimes(y)
        out.beatIntervals = zip(beats.dropFirst(), beats).map { $0 - $1 }
        let interval = SignalMath.median(out.beatIntervals)
        if interval > 0 { out.peakBPM = 60 / interval }
        let regular = out.beatIntervals.isEmpty ? 0 : Double(out.beatIntervals.filter {
            abs($0 - interval) <= config.beatTolerance * interval
        }.count) / Double(out.beatIntervals.count)

        guard let a = correlation.bpm, correlation.strength >= config.minAutocorrelation else { return reject(.notPeriodic) }
        guard let b = out.peakBPM, out.beatIntervals.count >= 2 else { return reject(.notPeriodic) }
        if correlation.ambiguous { return reject(.halfOrDouble) }
        guard abs(a - b) <= config.maxMethodDisagreementBPM else { return reject(.methodsDisagree) }
        guard regular >= config.minBeatRegularity else { return reject(.irregularBeats) }
        guard b >= config.minBPM, b <= config.maxBPM else { return reject(.outOfRange) }

        out.quality = min(1, max(0, (correlation.strength - 0.4) / 0.5)) * regular
        out.bpm = (a + b) / 2
        return out
    }

    /// Best source by signal quality. Keeps the previous one unless another is clearly better.
    func best(_ recording: Recording, previous: SignalSource?) -> WindowEstimate {
        let all = SignalSource.all.map { estimate(recording, source: $0) }
        let top = all.max { $0.quality < $1.quality }!
        if let p = previous.map({ all[$0.index] }), p.bpm != nil, p.quality >= 0.85 * top.quality { return p }
        if top.bpm != nil { return top }
        // Nothing passed: report the reason of the source that came closest.
        let order: [Rejection] = [.halfOrDouble, .methodsDisagree, .irregularBeats, .outOfRange, .notPeriodic,
                                  .movement, .noPulsation, .lowFrameRate, .channelUnusable, .notEnoughData]
        return all.min { x, z in
            (order.firstIndex(of: x.rejection ?? .notEnoughData) ?? 99) < (order.firstIndex(of: z.rejection ?? .notEnoughData) ?? 99)
        }!
    }

    private func correlationRate(_ y: [Double], unfiltered: [Double]) -> (bpm: Double?, strength: Double, ambiguous: Bool) {
        let lo = Int((hz * 60 / config.maxBPM).rounded(.down)), hi = Int((hz * 60 / config.minBPM).rounded(.up))
        // Compare at most lags that still leave a third of the window overlapping.
        let r = SignalMath.autocorrelation(y, maxLag: min(2 * hi + 4, y.count * 2 / 3))
        let limit = min(hi, r.count - 2)
        guard lo >= 1, limit > lo else { return (nil, 0, false) }
        let peaks = (max(2, lo / 2)..<(r.count - 1)).filter { r[$0] > r[$0 - 1] && r[$0] >= r[$0 + 1] && r[$0] > 0 }
        let candidates = peaks.filter { $0 >= lo && $0 <= limit }
        guard let strongest = candidates.map({ r[$0] }).max(),
              let k = candidates.first(where: { r[$0] >= 0.85 * strongest }) else { return (nil, 0, false) }

        let lag = Double(k) + SignalMath.vertex(r[k - 1], r[k], r[k + 1])
        func peak(near target: Double) -> Double? {
            peaks.filter { abs(Double($0) - target) <= max(1.5, 0.1 * target) }.map { r[$0] }.max()
        }
        // The real period may be twice as long, with a strong second harmonic imitating a beat ...
        var ambiguous = (peak(near: 2 * lag) ?? 0) > r[k] + 0.05
        // ... or half as long.
        if let half = peak(near: lag / 2), half >= 0.6 * r[k] { ambiguous = true }
        // A clear spectral line at half the rate also means the "beats" come in unequal pairs.
        // Uses the signal before filtering, because the filter weakens slow components.
        let f = hz / lag, step = min(2 * hz / Double(y.count), f / 4)
        func line(_ at: Double) -> Double { SignalMath.power(unfiltered, hz: hz, at: at) }
        let sub = line(f / 2)
        if sub > config.maxHalfRatePower * line(f), sub > 2.5 * max(line(f / 2 + step), line(f / 2 - step)) { ambiguous = true }
        return (60 * hz / lag, r[k], ambiguous)
    }

    /// Beat times in seconds from the start of the window.
    private func peakTimes(_ y: [Double]) -> [Double] {
        var found: [(i: Int, prominence: Double)] = []
        for i in 1..<(y.count - 1) where y[i] > y[i - 1] && y[i] >= y[i + 1] && y[i] > 0 {
            var left = y[i], right = y[i], j = i - 1
            while j >= 0 && y[j] <= y[i] { left = min(left, y[j]); j -= 1 }
            j = i + 1
            while j < y.count && y[j] <= y[i] { right = min(right, y[j]); j += 1 }
            found.append((i, y[i] - max(left, right)))
        }
        guard !found.isEmpty else { return [] }
        let sorted = found.map(\.prominence).sorted()
        // Reference is a typical large peak, not the largest one.
        let upper = Array(sorted.suffix(max(1, sorted.count / 2)))
        let reference = SignalMath.median(upper)
        let refractory = 60 / config.maxBPM * 0.95 * hz
        var kept: [Int] = []
        for p in found where p.prominence >= config.peakProminence * reference {
            if let last = kept.last, Double(p.i - last) < refractory {
                if y[p.i] > y[last] { kept[kept.count - 1] = p.i }
            } else { kept.append(p.i) }
        }
        return kept.map { (Double($0) + SignalMath.vertex(y[$0 - 1], y[$0], y[$0 + 1])) / hz }
    }

    // MARK: Whole measurement

    /// Combines separate stretches. Beat intervals are never taken across two stretches.
    func finalize(_ recordings: [Recording]) -> (result: PulseResult?, rejection: Rejection?) {
        let usable = recordings.filter { $0.duration >= config.minWindowSeconds }
        guard !usable.isEmpty else { return (nil, .notEnoughData) }
        let windows = usable.flatMap { r -> [Recording] in
            let start = r.times.first!, end = r.times.last!
            var out: [Recording] = [], t = start
            while true {
                out.append(r.slice(from: max(start, min(t, end - config.windowSeconds)), to: min(end, t + config.windowSeconds)))
                if t + config.windowSeconds >= end { break }
                t += config.finalWindowHop
            }
            return out
        }
        // Pick the source that stays good through the entire measurement.
        var chosen: (source: SignalSource, estimates: [WindowEstimate], score: Double)?
        for source in SignalSource.all {
            let e = windows.map { estimate($0, source: source) }
            let score = e.map(\.quality).reduce(0, +) / Double(e.count)
            if score > (chosen?.score ?? -1) { chosen = (source, e, score) }
        }
        let pick = chosen!
        let accepted = pick.estimates.filter { $0.bpm != nil }
        let firstRejection = pick.estimates.compactMap(\.rejection).first
        guard !accepted.isEmpty,
              Double(accepted.count) >= config.minAcceptedWindowFraction * Double(windows.count)
        else { return (nil, firstRejection ?? .inconsistentWindows) }

        let rates = accepted.map { $0.bpm! }
        guard rates.max()! - rates.min()! <= config.maxWindowSpreadBPM else { return (nil, .inconsistentWindows) }

        let whole = usable.map { estimate($0, source: pick.source) }
        let intervals = whole.flatMap(\.beatIntervals)
        guard intervals.count + usable.count >= config.minBeats else { return (nil, .notEnoughData) }
        if whole.contains(where: { $0.rejection == .halfOrDouble }) { return (nil, .halfOrDouble) }
        let byPeaks = 60 / SignalMath.median(intervals)
        let byCorrelation = SignalMath.median(accepted.compactMap(\.correlationBPM))
        guard abs(byPeaks - byCorrelation) <= config.maxMethodDisagreementBPM else { return (nil, .methodsDisagree) }
        guard byPeaks >= config.minBPM, byPeaks <= config.maxBPM else { return (nil, .outOfRange) }
        // Both methods already agree within the limit; their average is the least noisy value.
        return (PulseResult(bpm: Int(((byPeaks + byCorrelation) / 2).rounded()), peakBPM: byPeaks, correlationBPM: byCorrelation,
                            quality: pick.score, validSeconds: usable.map(\.duration).reduce(0, +),
                            beatCount: intervals.count + usable.count, source: pick.source), nil)
    }

    // MARK: Drawing

    /// The real filtered signal, newest value last. Uses only past samples so drawn points do not move.
    func waveform(_ recording: Recording, source: SignalSource, seconds: Double) -> [Double] {
        guard let end = recording.times.last else { return [] }
        let r = recording.slice(from: end - seconds - 3, to: end)
        let raw = r.values[source.index]
        guard r.times.count > 10, !raw.contains(where: \.isNaN) else { return [] }
        let even = SignalMath.resample(times: r.times[...], values: raw[...], hz: hz)
        let mean = even.reduce(0, +) / Double(even.count)
        guard mean > 0 else { return [] }
        let y = filter.causal(even.map { -($0 - mean) / mean })
        // Drop the filter start-up part unless the recording is still short.
        return Array(y.dropFirst(min(Int(hz), y.count / 3)).suffix(Int(seconds * hz)))
    }
}
