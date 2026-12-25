import Foundation

enum SignalMath {
    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    /// Linear interpolation on real timestamps. The caller guarantees there are no long gaps.
    static func resample(times: ArraySlice<Double>, values: ArraySlice<Double>, hz: Double) -> [Double] {
        guard times.count > 1, let first = times.first, let last = times.last else { return [] }
        let count = Int(((last - first) * hz).rounded(.down)) + 1
        var out = [Double](); out.reserveCapacity(count)
        var j = times.startIndex
        let offset = values.startIndex - times.startIndex
        for i in 0..<count {
            let t = first + Double(i) / hz
            while j < times.endIndex - 2 && times[j + 1] < t { j += 1 }
            let span = times[j + 1] - times[j]
            let f = span > 0 ? min(max((t - times[j]) / span, 0), 1) : 0
            out.append(values[j + offset] + (values[j + 1 + offset] - values[j + offset]) * f)
        }
        return out
    }

    /// Fractional change from the average with the straight-line drift removed.
    /// More blood absorbs more light, so the sign is flipped to make a beat point upward.
    static func normalizedPulse(_ x: [Double]) -> [Double] {
        let n = Double(x.count)
        guard n > 1 else { return [] }
        let mean = x.reduce(0, +) / n
        guard mean > 0 else { return [] }
        let mid = (n - 1) / 2
        var num = 0.0, den = 0.0
        for (i, v) in x.enumerated() { let d = Double(i) - mid; num += d * (v - mean); den += d * d }
        let slope = num / den
        return x.enumerated().map { -($0.element - mean - slope * (Double($0.offset) - mid)) / mean }
    }

    /// Normalized autocorrelation for lags 0...maxLag.
    static func autocorrelation(_ y: [Double], maxLag: Int) -> [Double] {
        let n = y.count
        return (0...max(0, min(maxLag, n - 2))).map { k in
            var s = 0.0, a = 0.0, b = 0.0
            for i in 0..<(n - k) { s += y[i] * y[i + k]; a += y[i] * y[i]; b += y[i + k] * y[i + k] }
            let d = (a * b).squareRoot()
            return d > 0 ? s / d : 0
        }
    }

    /// Sub-sample offset of a maximum from three neighbouring points.
    static func vertex(_ l: Double, _ c: Double, _ r: Double) -> Double {
        let d = l - 2 * c + r
        return d < 0 ? min(max((l - r) / (2 * d), -0.5), 0.5) : 0
    }

    /// Divides by a running level so one large beat does not hide the smaller ones.
    static func levelled(_ y: [Double], window: Int) -> [Double] {
        var sums = [0.0]; sums.reserveCapacity(y.count + 1)
        for v in y { sums.append(sums.last! + v * v) }
        let total = (sums.last! / Double(max(y.count, 1))).squareRoot()
        guard total > 0 else { return y }
        let h = window / 2
        return y.indices.map { i in
            let a = max(0, i - h), b = min(y.count, i + h + 1)
            let level = ((sums[b] - sums[a]) / Double(b - a)).squareRoot()
            return y[i] / max(level, 0.2 * total)
        }
    }

    /// Power at one frequency with a Hann window.
    static func power(_ y: [Double], hz: Double, at f: Double) -> Double {
        var c = 0.0, s = 0.0
        let n = Double(y.count)
        for (i, v) in y.enumerated() {
            let w = 0.5 - 0.5 * cos(2 * .pi * Double(i) / (n - 1))
            let p = 2 * .pi * f * Double(i) / hz
            c += v * w * cos(p); s += v * w * sin(p)
        }
        return c * c + s * s
    }
}

/// Second-order Butterworth high-pass followed by second-order low-pass.
struct BandPass {
    private struct Biquad {
        var b0, b1, b2, a1, a2: Double
        func run(_ x: [Double]) -> [Double] {
            // Start from the steady state of the first value to shorten the start-up transient.
            guard let first = x.first else { return [] }
            let gain = (b0 + b1 + b2) / (1 + a1 + a2)
            let y0 = gain * first
            var x1 = first, x2 = first, y1 = y0, y2 = y0
            return x.map { v in
                let y = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                x2 = x1; x1 = v; y2 = y1; y1 = y
                return y
            }
        }
    }
    private let stages: [Biquad]

    init(low: Double, high: Double, hz: Double) {
        func coefficients(_ f: Double, highPass: Bool) -> Biquad {
            let w = 2 * Double.pi * f / hz
            let alpha = sin(w) / 2.0.squareRoot(), c = cos(w), a0 = 1 + alpha
            let edge = highPass ? (1 + c) : (1 - c)
            return Biquad(b0: edge / 2 / a0, b1: (highPass ? -edge : edge) / a0, b2: edge / 2 / a0,
                          a1: -2 * c / a0, a2: (1 - alpha) / a0)
        }
        stages = [coefficients(low, highPass: true), coefficients(high, highPass: false)]
    }

    func causal(_ x: [Double]) -> [Double] { stages.reduce(x) { $1.run($0) } }

    /// Forward and backward pass, so peaks are not shifted in time. Padding is mirrored and removed.
    func zeroPhase(_ x: [Double], pad: Int) -> [Double] {
        let p = min(pad, x.count - 1)
        guard p > 0, let first = x.first, let last = x.last else { return x }
        let head = (1...p).reversed().map { 2 * first - x[$0] }
        let tail = (1...p).map { 2 * last - x[x.count - 1 - $0] }
        let forward = causal(head + x + tail)
        let both = Array(causal(forward.reversed()).reversed())
        return Array(both[p..<(p + x.count)])
    }
}
