import Foundation

public enum ContactVerdict: String, Equatable {
    case contact, noFinger, partial, tooDark, saturated
}

/// Decides only whether a finger covers the lens. Pulse quality is judged separately.
public struct FingerDetector {
    private let config: PulseConfig
    public init(config: PulseConfig = PulseConfig()) { self.config = config }

    public func isUsable(_ stats: RegionStats, _ channel: PulseChannel) -> Bool {
        stats.clipped(channel) <= config.maxClippedFraction && stats.mean(channel) >= config.minUsableChannelMean
    }

    public func classify(_ sample: FrameSample) -> ContactVerdict {
        let full = sample[.full]
        if max(full.red, full.green, full.blue) < config.minBrightestChannel { return .tooDark }
        // Red alone may clip under the flash. That is fine while another channel still carries light changes.
        if !PulseChannel.allCases.contains(where: { isUsable(full, $0) }) { return .saturated }

        let quadrants = FrameRegion.quadrants.map { sample[$0] }
        let reddish = quadrants.filter {
            $0.red >= config.minRedOverGreen * $0.green
                && $0.red >= config.minRedOverBlue * $0.blue
                && $0.red - $0.green >= config.minRedMinusGreen
        }.count
        if reddish < 2 { return .noFinger }
        if full.texture > config.maxTexture { return .noFinger }
        if reddish < 4 { return .partial }

        let shares = quadrants.map { $0.red / max($0.red + $0.green + $0.blue, 1) }
        if shares.max()! - shares.min()! > config.maxRedShareSpread { return .partial }
        let lumas = quadrants.map(\.luma)
        if lumas.min()! < config.minRegionBrightnessRatio * lumas.max()! { return .partial }
        return .contact
    }
}
