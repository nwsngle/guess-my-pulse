import Foundation

/// Every tunable number lives here. These are engineering starting values to be
/// adjusted with device tests. They are not a validated measurement range.
public struct PulseConfig: Equatable {
    // MARK: Session timing (seconds)
    public var settleSeconds = 2.0
    /// Exposure, focus and white balance are locked this long after contact.
    public var lockAfterSeconds = 1.2
    public var targetCleanSeconds = 28.0
    /// Hard limit from the moment the flash turns on, waiting and retries included.
    public var maxFlashSeconds = 45.0
    /// Move to the next lens when the current one has seen no finger for this long.
    public var lensScanSeconds = 4.0

    // MARK: Camera
    public var targetFPS = 30.0
    public var torchLevel: Float = 0.3

    // MARK: Finger contact
    public var contactHoldSeconds = 0.3
    /// Samples stop at the first frame without contact. Progress resets after this.
    public var contactLostSeconds = 0.25
    public var minBrightestChannel = 25.0
    public var minUsableChannelMean = 3.0
    public var clipLevel = 250
    public var maxClippedFraction = 0.2
    public var minRedOverGreen = 1.4
    public var minRedOverBlue = 1.25
    public var minRedMinusGreen = 20.0
    public var maxRedShareSpread = 0.2
    public var minRegionBrightnessRatio = 0.12
    public var maxTexture = 0.10

    // MARK: Sampling
    public var resampleHz = 30.0
    /// Longer gaps are never interpolated. They split the recording.
    public var maxGapSeconds = 0.15
    public var minMedianFPS = 18.0
    /// Frame-to-frame relative brightness step that counts as movement.
    public var maxFrameJump = 0.06

    // MARK: Filter
    public var bandLowHz = 0.5
    public var bandHighHz = 4.0

    // MARK: Estimation
    public var minBPM = 40.0
    public var maxBPM = 210.0
    public var windowSeconds = 8.0
    public var minWindowSeconds = 5.0
    public var evaluationInterval = 0.5
    public var maxMethodDisagreementBPM = 5.0
    public var minAutocorrelation = 0.55
    /// Power at half the rate, relative to the rate itself, that makes the reading ambiguous.
    public var maxHalfRatePower = 0.015
    public var minBeatRegularity = 0.7
    public var beatTolerance = 0.25
    public var minRelativeAmplitude = 0.0003
    public var maxRelativeAmplitude = 0.10
    public var peakProminence = 0.45

    // MARK: Final decision
    public var finalWindowHop = 4.0
    public var minAcceptedWindowFraction = 0.75
    public var maxWindowSpreadBPM = 14.0
    public var minBeats = 15

    // MARK: Live display
    /// Consecutive agreeing evaluations needed before a live number appears.
    public var liveAgreementCount = 3
    public var liveAgreementBPM = 6.0
    public var waveformSeconds = 6.0

    public init() {}
}
