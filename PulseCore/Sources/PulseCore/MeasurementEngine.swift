import Foundation

public enum MeasurementPhase: Equatable {
    case waitingForFinger, settling, measuring, weakSignal
    case finished(PulseResult)
}

/// Everything the screen may show. Numbers are nil unless the signal supports them.
public struct EngineSnapshot: Equatable {
    public var phase: MeasurementPhase = .waitingForFinger
    public var contact: ContactVerdict = .noFinger
    public var cleanSeconds = 0.0
    public var targetSeconds = 0.0
    /// Provisional rate from recent clean signal. nil when the signal is weak or still unknown.
    public var liveBPM: Int?
    /// 0...1 describes the signal, not the person. nil before the first evaluation.
    public var quality: Double?
    /// Real filtered signal. Empty when no pulse has been recognised in it.
    public var waveform: [Double] = []
    public var wantsCameraLock = false
    // Details for the debug panel.
    public var fps = 0.0
    public var lens: Lens = .wide
    public var source: SignalSource?
    public var peakBPM: Double?
    public var correlationBPM: Double?
    public var lastRejection: Rejection?
    public var frame: RegionStats?
    public init() {}
}

/// Turns frame averages into a measurement. Has no access to earlier results or reference values.
/// Not thread safe: use one instance per session, from one queue.
public final class MeasurementEngine {
    private let config: PulseConfig
    private let detector: FingerDetector
    private let estimator: PulseEstimator

    private var snapshot = EngineSnapshot()
    private var lastTime: Double?
    private var frameTimes: [Double] = []
    private var contactSince: Double?
    private var lostSince: Double?
    private var settleStart = 0.0

    private var accepted: [Recording] = []
    private var current = Recording()
    /// End of the part of `current` that has been judged clean.
    private var cleanUntil: Double?
    private var lastEvaluation = 0.0
    private var lastFrame: RegionStats?
    private var recentRates: [Double] = []
    private var framesSinceDraw = 0

    public init(config: PulseConfig = PulseConfig()) {
        self.config = config
        detector = FingerDetector(config: config)
        estimator = PulseEstimator(config: config)
        snapshot.targetSeconds = config.targetCleanSeconds
    }

    public func process(_ sample: FrameSample) -> EngineSnapshot {
        if case .finished = snapshot.phase { return snapshot }
        if let last = lastTime, sample.time <= last { return snapshot }
        if sample.lens != snapshot.lens {
            snapshot.lens = sample.lens
            frameTimes = []
            restart()
        }
        let previousTime = lastTime
        lastTime = sample.time
        trackFrameRate(sample.time)
        snapshot.contact = detector.classify(sample)
        snapshot.frame = sample[.full]

        guard snapshot.contact == .contact else { lostContact(at: sample.time); return snapshot }
        lostSince = nil

        switch snapshot.phase {
        case .waitingForFinger:
            // A stall in the video must not count as steady contact.
            if let p = previousTime, sample.time - p > config.contactHoldSeconds { contactSince = nil }
            let since = contactSince ?? sample.time
            contactSince = since
            if sample.time - since >= config.contactHoldSeconds {
                snapshot.phase = .settling
                settleStart = sample.time
            }
        case .settling:
            let elapsed = sample.time - settleStart
            if elapsed >= config.lockAfterSeconds { snapshot.wantsCameraLock = true }
            if elapsed >= config.settleSeconds {
                clearMeasurement()
                snapshot.phase = .measuring
                lastEvaluation = sample.time
            }
        case .measuring, .weakSignal:
            measure(sample)
        case .finished:
            break
        }
        return snapshot
    }

    // MARK: Contact

    private func lostContact(at time: Double) {
        contactSince = nil
        lastFrame = nil
        guard snapshot.phase != .waitingForFinger else { return }
        // This frame is already excluded. Reset as soon as it is clearly not a single bad frame.
        let since = lostSince ?? time
        lostSince = since
        if time - since >= config.contactLostSeconds { restart() }
    }

    private func restart() {
        clearMeasurement()
        contactSince = nil
        lostSince = nil
        snapshot.phase = .waitingForFinger
        snapshot.wantsCameraLock = false
    }

    private func clearMeasurement() {
        accepted = []
        current = Recording()
        cleanUntil = nil
        lastFrame = nil
        recentRates = []
        framesSinceDraw = 0
        snapshot.cleanSeconds = 0
        snapshot.liveBPM = nil
        snapshot.quality = nil
        snapshot.waveform = []
        snapshot.source = nil
        snapshot.peakBPM = nil
        snapshot.correlationBPM = nil
    }

    // MARK: Measuring

    private func measure(_ sample: FrameSample) {
        let now = sample.time
        if let last = current.times.last, now - last > config.maxGapSeconds {
            closeCurrent(reason: nil)
        }
        if let previous = lastFrame, jumped(previous, sample[.full]) {
            closeCurrent(reason: .movement)
            goWeak(.movement)
        }
        lastFrame = sample[.full]

        var values: [Double] = []
        values.reserveCapacity(SignalSource.all.count)
        for source in SignalSource.all {
            let stats = sample[source.region]
            values.append(detector.isUsable(stats, source.channel) ? stats.mean(source.channel) : .nan)
        }
        current.append(time: now, values: values)

        if now - lastEvaluation >= config.evaluationInterval {
            lastEvaluation = now
            if current.duration >= config.minWindowSeconds { evaluate(now) }
        }
        draw()
    }

    private func jumped(_ a: RegionStats, _ b: RegionStats) -> Bool {
        PulseChannel.allCases.contains { c in
            // Very dark channels change by large fractions from noise alone.
            let m = a.mean(c)
            return m >= 10 && detector.isUsable(a, c) && detector.isUsable(b, c) && abs(b.mean(c) - m) / m > config.maxFrameJump
        }
    }

    private func evaluate(_ now: Double) {
        let window = current.slice(from: now - config.windowSeconds, to: now)
        let e = estimator.best(window, previous: snapshot.source)
        snapshot.peakBPM = e.peakBPM
        snapshot.correlationBPM = e.correlationBPM
        guard let bpm = e.bpm else {
            if cleanUntil != nil {
                closeCurrent(reason: e.rejection)
            } else if current.duration > config.minWindowSeconds {
                // Never been clean: slide forward and keep only the recent part.
                current = current.slice(from: now - config.minWindowSeconds + 2 * config.evaluationInterval, to: now)
            }
            goWeak(e.rejection)
            return
        }
        snapshot.source = e.source
        snapshot.quality = e.quality
        snapshot.phase = .measuring
        cleanUntil = now
        updateLive(bpm)

        let clean = accepted.map(\.duration).reduce(0, +) + current.duration
        snapshot.cleanSeconds = min(clean, config.targetCleanSeconds)
        if clean >= config.targetCleanSeconds {
            let final = estimator.finalize(accepted + [current])
            if let result = final.result {
                snapshot.phase = .finished(result)
                snapshot.liveBPM = nil
                snapshot.peakBPM = result.peakBPM
                snapshot.correlationBPM = result.correlationBPM
                snapshot.source = result.source
            } else {
                // Enough time but not convincing. Keep trying until the flash limit; never show a number.
                goWeak(final.rejection)
            }
        }
    }

    /// Keeps the clean part of the current stretch and starts a new one after the disturbance.
    private func closeCurrent(reason: Rejection?) {
        if let until = cleanUntil, let start = current.times.first {
            let part = current.slice(from: start, to: until)
            if part.duration >= config.minWindowSeconds { accepted.append(part) }
        }
        current = Recording()
        cleanUntil = nil
        recentRates = []
        snapshot.liveBPM = nil
        snapshot.cleanSeconds = min(accepted.map(\.duration).reduce(0, +), config.targetCleanSeconds)
        if let reason { snapshot.lastRejection = reason }
    }

    private func goWeak(_ reason: Rejection?) {
        snapshot.phase = .weakSignal
        snapshot.quality = 0
        snapshot.liveBPM = nil
        snapshot.waveform = []
        recentRates = []
        if let reason { snapshot.lastRejection = reason }
    }

    private func updateLive(_ bpm: Double) {
        recentRates = (recentRates + [bpm]).suffix(config.liveAgreementCount)
        let steady = recentRates.count == config.liveAgreementCount
            && recentRates.max()! - recentRates.min()! <= config.liveAgreementBPM
        snapshot.liveBPM = steady ? Int(SignalMath.median(recentRates).rounded()) : nil
    }

    private func draw() {
        framesSinceDraw += 1
        guard framesSinceDraw >= 2 else { return }
        framesSinceDraw = 0
        // Only a stretch in which a pulse has been recognised is drawn. Noise is never shown as a beat.
        guard snapshot.phase == .measuring, cleanUntil != nil, let source = snapshot.source else {
            snapshot.waveform = []
            return
        }
        snapshot.waveform = estimator.waveform(current, source: source, seconds: config.waveformSeconds)
    }

    private func trackFrameRate(_ time: Double) {
        frameTimes.append(time)
        if frameTimes.count > 31 { frameTimes.removeFirst() }
        if let first = frameTimes.first, time > first { snapshot.fps = Double(frameTimes.count - 1) / (time - first) }
    }
}
