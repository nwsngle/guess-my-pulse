import Foundation

public enum Lens: String, CaseIterable, Equatable {
    case wide, telephoto, ultraWide
}

public enum PulseChannel: Int, CaseIterable, Equatable {
    case red, green, blue
    public var name: String { ["R", "G", "B"][rawValue] }
}

public enum FrameRegion: Int, CaseIterable, Equatable {
    case full, center, topLeft, topRight, bottomLeft, bottomRight
    public static let quadrants: [FrameRegion] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
}

/// Averages of one image region. The image itself is never kept.
public struct RegionStats: Equatable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var redClipped: Double
    public var greenClipped: Double
    public var blueClipped: Double
    public var luma: Double
    /// Mean brightness step between neighbouring samples divided by brightness.
    public var texture: Double

    public init(red: Double, green: Double, blue: Double,
                redClipped: Double = 0, greenClipped: Double = 0, blueClipped: Double = 0,
                texture: Double = 0.01) {
        self.red = red; self.green = green; self.blue = blue
        self.redClipped = redClipped; self.greenClipped = greenClipped; self.blueClipped = blueClipped
        self.luma = 0.299 * red + 0.587 * green + 0.114 * blue
        self.texture = texture
    }

    public func mean(_ channel: PulseChannel) -> Double {
        switch channel { case .red: return red; case .green: return green; case .blue: return blue }
    }
    public func clipped(_ channel: PulseChannel) -> Double {
        switch channel { case .red: return redClipped; case .green: return greenClipped; case .blue: return blueClipped }
    }
}

public struct FrameSample: Equatable {
    public var time: Double
    public var lens: Lens
    /// Indexed by `FrameRegion.rawValue`.
    public var regions: [RegionStats]

    public init(time: Double, lens: Lens = .wide, regions: [RegionStats]) {
        self.time = time; self.lens = lens; self.regions = regions
    }
    public subscript(_ region: FrameRegion) -> RegionStats { regions[region.rawValue] }
}

/// Turns a BGRA frame into region averages.
public struct FrameAnalyzer {
    private struct Cell {
        var r = 0, g = 0, b = 0, rc = 0, gc = 0, bc = 0, step = 0, steps = 0, luma = 0, n = 0
        static func += (a: inout Cell, o: Cell) {
            a.r += o.r; a.g += o.g; a.b += o.b; a.rc += o.rc; a.gc += o.gc; a.bc += o.bc
            a.step += o.step; a.steps += o.steps; a.luma += o.luma; a.n += o.n
        }
        var stats: RegionStats {
            let c = Double(max(n, 1))
            let brightness = Double(luma) / c
            let change = Double(step) / Double(max(steps, 1))
            return RegionStats(red: Double(r) / c, green: Double(g) / c, blue: Double(b) / c,
                               redClipped: Double(rc) / c, greenClipped: Double(gc) / c, blueClipped: Double(bc) / c,
                               texture: change / max(brightness, 1))
        }
    }

    private let clip: Int
    private let stride: Int

    public init(config: PulseConfig = PulseConfig(), pixelStride: Int = 2) {
        clip = config.clipLevel
        stride = max(1, pixelStride)
    }

    public func analyze(bgra base: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int,
                        time: Double, lens: Lens) -> FrameSample {
        var cells = [Cell](repeating: Cell(), count: 16)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for cy in 0..<4 {
            for cx in 0..<4 {
                var cell = Cell()
                let x0 = width * cx / 4, x1 = width * (cx + 1) / 4
                var y = height * cy / 4
                let y1 = height * (cy + 1) / 4
                while y < y1 {
                    let row = bytes + y * bytesPerRow
                    var previous = -1
                    var x = x0
                    while x < x1 {
                        let p = row + x * 4
                        let b = Int(p[0]), g = Int(p[1]), r = Int(p[2])
                        cell.r += r; cell.g += g; cell.b += b
                        if r >= clip { cell.rc += 1 }
                        if g >= clip { cell.gc += 1 }
                        if b >= clip { cell.bc += 1 }
                        let l = (77 * r + 150 * g + 29 * b) >> 8
                        cell.luma += l
                        if previous >= 0 { cell.step += abs(l - previous); cell.steps += 1 }
                        previous = l
                        cell.n += 1
                        x += stride
                    }
                    y += stride
                }
                cells[cy * 4 + cx] = cell
            }
        }
        func merge(_ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>) -> RegionStats {
            var total = Cell()
            for y in ys { for x in xs { total += cells[y * 4 + x] } }
            return total.stats
        }
        return FrameSample(time: time, lens: lens, regions: [
            merge(0...3, 0...3), merge(1...2, 1...2),
            merge(0...1, 0...1), merge(2...3, 0...1),
            merge(0...1, 2...3), merge(2...3, 2...3),
        ])
    }
}
