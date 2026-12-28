import Foundation

/// Everything that controls the sonar head tracker. All fields have working
/// defaults; most apps only touch `calibration` (saved per user) and maybe
/// `smoothing`.
public struct SonarConfiguration: Sendable, Codable, Equatable {
    /// Tones (Hz, whole numbers) played on the left speaker.
    /// Several tones per side average out phase noise and room reflections.
    public var leftFrequencies: [Int]
    /// Tones (Hz, whole numbers) played on the right speaker.
    public var rightFrequencies: [Int]
    /// Total level of the tones on each side, in dBFS.
    public var toneLevelDB: Double
    /// Analysis window length (seconds). Longer = less noise, more latency.
    public var windowDuration: Double
    /// Time between pose updates (seconds). Must not exceed `windowDuration`.
    public var hopDuration: Double
    /// Speed of sound (m/s). 343 at 20 °C; ~+0.6 per °C.
    public var speedOfSound: Double
    /// A tone is used only while its SNR is at least this (dB).
    public var minimumSNRDB: Double
    /// Reference bin for measuring the noise floor; nil = chosen automatically.
    public var noiseFrequency: Int?
    public var smoothing: SmoothingConfiguration
    public var calibration: SonarCalibration
    /// How slowly the estimate of clock drift (which corrupts pitch) adapts.
    public var pitchDriftTimeConstant: Double
    /// Upper bound on how far `pose(at:)` will extrapolate into the future.
    public var maxPredictionInterval: Double
    /// If set, yaw slowly returns to centre with this time constant (seconds)
    /// — a "lazy follow" mode for body-locked screens. nil = off.
    public var yawAutoCenterTimeConstant: Double?
    /// How the tones on each side are combined. `.equal` measured best on
    /// device (SonarProbe, ARKit ground truth): SNR weighting lets one strong
    /// but reflection-biased tone dominate.
    public var toneWeighting: ToneWeighting
    /// A tone joins or leaves the average gradually over this time (seconds)
    /// instead of switching. Switching made the output jump several degrees
    /// whenever a tone crossed the SNR threshold (hundreds of jumps/min on
    /// device); a 0.2 s fade removed them with no loss of accuracy. 0 = switch.
    public var toneFadeDuration: Double
    /// A tone rejoins only once its SNR is this far above `minimumSNRDB`
    /// (it leaves below `minimumSNRDB`), so it can't flicker at the threshold.
    public var toneJoinMarginDB: Double
    /// Re-align a tone to the other tones when it comes back after fading.
    /// Off by default: faded tones keep their own continuous phase tracking,
    /// which measured better on device; re-aligning carries reflection
    /// differences between tones into the output.
    public var rebaseReturningTones: Bool
    /// With continuous tracking, a tone whose SNR falls below this (dB) is
    /// paused (its phase is noise) and resumes 3 dB above it, picking the
    /// phase cycle that matches how far its side moved meanwhile. On device
    /// replays this cut yaw error 6.1° → 4.4° on average; it also covers
    /// dropped audio and tones that vanish completely.
    public var tonePauseSNRDB: Double
    /// Pause tracking during broadband noise bursts (coughs, claps): the
    /// noise level over the last 50 ms is this many dB above its level over
    /// the last 2 s. The output holds, then each tone resumes from its last
    /// good phase. On device a cough otherwise left a lasting ~30° offset.
    /// nil = off.
    public var noiseBurstThresholdDB: Double?

    public init(
        leftFrequencies: [Int] = SonarConfiguration.defaultLeftFrequencies,
        rightFrequencies: [Int] = SonarConfiguration.defaultRightFrequencies,
        toneLevelDB: Double = -20,
        windowDuration: Double = 0.010,
        hopDuration: Double = 0.005,
        speedOfSound: Double = 343,
        minimumSNRDB: Double = 10,
        noiseFrequency: Int? = nil,
        smoothing: SmoothingConfiguration = .init(),
        calibration: SonarCalibration = .init(),
        pitchDriftTimeConstant: Double = 30,
        maxPredictionInterval: Double = 0.05,
        yawAutoCenterTimeConstant: Double? = nil,
        toneWeighting: ToneWeighting = .equal,
        toneFadeDuration: Double = 0.2,
        toneJoinMarginDB: Double = 3,
        rebaseReturningTones: Bool = false,
        tonePauseSNRDB: Double = 3,
        noiseBurstThresholdDB: Double? = 10
    ) {
        self.leftFrequencies = leftFrequencies
        self.rightFrequencies = rightFrequencies
        self.toneLevelDB = toneLevelDB
        self.windowDuration = windowDuration
        self.hopDuration = hopDuration
        self.speedOfSound = speedOfSound
        self.minimumSNRDB = minimumSNRDB
        self.noiseFrequency = noiseFrequency
        self.smoothing = smoothing
        self.calibration = calibration
        self.pitchDriftTimeConstant = pitchDriftTimeConstant
        self.maxPredictionInterval = maxPredictionInterval
        self.yawAutoCenterTimeConstant = yawAutoCenterTimeConstant
        self.toneWeighting = toneWeighting
        self.toneFadeDuration = toneFadeDuration
        self.toneJoinMarginDB = toneJoinMarginDB
        self.rebaseReturningTones = rebaseReturningTones
        self.tonePauseSNRDB = tonePauseSNRDB
        self.noiseBurstThresholdDB = noiseBurstThresholdDB
    }

    /// Default tones: four per side spread over 17–19.5 kHz. VITURE glasses
    /// are flat to 19.5 kHz and roll off above (−5.6 dB at 20 kHz, −18.5 dB at
    /// 20.5 kHz). Wider spacing makes multipath fades less correlated between
    /// tones; on device it cut yaw error vs ARKit from 2.9° to 1.3°. Tones are
    /// ≥ 200 Hz apart for the 10 ms Hann window.
    public static let defaultLeftFrequencies = [17_000, 17_800, 18_600, 19_200]
    public static let defaultRightFrequencies = [17_400, 18_200, 19_000, 19_500]
    /// The 0.1.0 defaults (two tones per side up to 20.5 kHz).
    public static let legacyLeftFrequencies = [19_000, 20_000]
    public static let legacyRightFrequencies = [19_500, 20_500]

    private enum CodingKeys: String, CodingKey {
        case leftFrequencies, rightFrequencies, toneLevelDB, windowDuration, hopDuration, speedOfSound
        case minimumSNRDB, noiseFrequency, smoothing, calibration, pitchDriftTimeConstant
        case maxPredictionInterval, yawAutoCenterTimeConstant
        case toneWeighting, toneFadeDuration, toneJoinMarginDB, rebaseReturningTones, tonePauseSNRDB
        case noiseBurstThresholdDB
    }

    /// Decodes configurations saved by older versions; missing settings get
    /// today's defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SonarConfiguration()
        self.init(
            leftFrequencies: try c.decodeIfPresent([Int].self, forKey: .leftFrequencies) ?? d.leftFrequencies,
            rightFrequencies: try c.decodeIfPresent([Int].self, forKey: .rightFrequencies) ?? d.rightFrequencies,
            toneLevelDB: try c.decodeIfPresent(Double.self, forKey: .toneLevelDB) ?? d.toneLevelDB,
            windowDuration: try c.decodeIfPresent(Double.self, forKey: .windowDuration) ?? d.windowDuration,
            hopDuration: try c.decodeIfPresent(Double.self, forKey: .hopDuration) ?? d.hopDuration,
            speedOfSound: try c.decodeIfPresent(Double.self, forKey: .speedOfSound) ?? d.speedOfSound,
            minimumSNRDB: try c.decodeIfPresent(Double.self, forKey: .minimumSNRDB) ?? d.minimumSNRDB,
            noiseFrequency: try c.decodeIfPresent(Int.self, forKey: .noiseFrequency),
            smoothing: try c.decodeIfPresent(SmoothingConfiguration.self, forKey: .smoothing) ?? d.smoothing,
            calibration: try c.decodeIfPresent(SonarCalibration.self, forKey: .calibration) ?? d.calibration,
            pitchDriftTimeConstant: try c.decodeIfPresent(Double.self, forKey: .pitchDriftTimeConstant) ?? d.pitchDriftTimeConstant,
            maxPredictionInterval: try c.decodeIfPresent(Double.self, forKey: .maxPredictionInterval) ?? d.maxPredictionInterval,
            yawAutoCenterTimeConstant: try c.decodeIfPresent(Double.self, forKey: .yawAutoCenterTimeConstant),
            toneWeighting: try c.decodeIfPresent(ToneWeighting.self, forKey: .toneWeighting) ?? d.toneWeighting,
            toneFadeDuration: try c.decodeIfPresent(Double.self, forKey: .toneFadeDuration) ?? d.toneFadeDuration,
            toneJoinMarginDB: try c.decodeIfPresent(Double.self, forKey: .toneJoinMarginDB) ?? d.toneJoinMarginDB,
            rebaseReturningTones: try c.decodeIfPresent(Bool.self, forKey: .rebaseReturningTones) ?? d.rebaseReturningTones,
            tonePauseSNRDB: try c.decodeIfPresent(Double.self, forKey: .tonePauseSNRDB) ?? d.tonePauseSNRDB,
            noiseBurstThresholdDB: c.contains(.noiseBurstThresholdDB)
                ? try c.decodeIfPresent(Double.self, forKey: .noiseBurstThresholdDB) : d.noiseBurstThresholdDB)
    }

    /// Writes `noiseBurstThresholdDB` even when nil (off). A missing key means an older version saved the file.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(leftFrequencies, forKey: .leftFrequencies)
        try c.encode(rightFrequencies, forKey: .rightFrequencies)
        try c.encode(toneLevelDB, forKey: .toneLevelDB)
        try c.encode(windowDuration, forKey: .windowDuration)
        try c.encode(hopDuration, forKey: .hopDuration)
        try c.encode(speedOfSound, forKey: .speedOfSound)
        try c.encode(minimumSNRDB, forKey: .minimumSNRDB)
        try c.encodeIfPresent(noiseFrequency, forKey: .noiseFrequency)
        try c.encode(smoothing, forKey: .smoothing)
        try c.encode(calibration, forKey: .calibration)
        try c.encode(pitchDriftTimeConstant, forKey: .pitchDriftTimeConstant)
        try c.encode(maxPredictionInterval, forKey: .maxPredictionInterval)
        try c.encodeIfPresent(yawAutoCenterTimeConstant, forKey: .yawAutoCenterTimeConstant)
        try c.encode(toneWeighting, forKey: .toneWeighting)
        try c.encode(toneFadeDuration, forKey: .toneFadeDuration)
        try c.encode(toneJoinMarginDB, forKey: .toneJoinMarginDB)
        try c.encode(rebaseReturningTones, forKey: .rebaseReturningTones)
        try c.encode(tonePauseSNRDB, forKey: .tonePauseSNRDB)
        try c.encode(noiseBurstThresholdDB, forKey: .noiseBurstThresholdDB)
    }

    /// All tone frequencies, left then right.
    public var allFrequencies: [Int] { leftFrequencies + rightFrequencies }

    /// The noise reference frequency actually used.
    public var resolvedNoiseFrequency: Int {
        if let noiseFrequency { return noiseFrequency }
        let tones = allFrequencies
        guard let lo = tones.min(), let hi = tones.max() else { return 19_800 }
        // Closest bin to the middle of the band (100 Hz grid) that is at least
        // 300 Hz from every tone, so it measures noise, not tone leakage.
        let mid = (lo + hi) / 2 / 100 * 100
        for step in 0...40 {
            for f in [mid - step * 100, mid + step * 100] {
                let distance = tones.map { abs($0 - f) }.min() ?? 0
                if distance >= 300 { return f }
            }
        }
        return hi + 400
    }
}

/// How the tones on one side are averaged.
public enum ToneWeighting: String, Sendable, Codable, CaseIterable {
    /// Every usable tone counts the same (default; best on device).
    case equal
    /// Weighted by SNR (inverse phase-noise variance), as in 0.1.0.
    case snr
}

/// Jitter control.
///
/// Two stages:
/// 1. A constant-velocity **Kalman filter** on the left/right path difference.
///    It weights each measurement by its SNR, rejects outliers (reflections,
///    cycle slips) and provides the velocity used for latency prediction.
/// 2. A **One-Euro filter** on the output angles: heavy smoothing when your
///    head is still (kills residual jitter), light smoothing when moving
///    (keeps it responsive).
public struct SmoothingConfiguration: Sendable, Codable, Equatable {
    public var kalmanEnabled: Bool
    /// Expected head "acceleration" noise, as path-difference m/s².
    /// Lower = smoother but slower to follow quick turns.
    public var kalmanAccelerationNoise: Double
    /// Reject a measurement whose innovation exceeds this many standard deviations.
    public var outlierGateSigma: Double
    /// Minimum assumed measurement noise (mm). Real-world error (reflections,
    /// small body movements) is larger than the SNR alone predicts; raising
    /// this smooths more.
    public var measurementNoiseFloorMM: Double
    /// Learn the real measurement noise while the head is still and use it
    /// when larger than the SNR-based estimate. Keeps smoothing and outlier
    /// rejection right on any device/pocket/room without hand-tuning.
    public var adaptiveMeasurementNoise: Bool
    /// Stillness lock: while the head is still, hold the output completely
    /// steady until it moves more than this many degrees. nil = off.
    public var stillnessLockDegrees: Double?
    /// Below this speed (°/s) the head counts as still.
    public var stillnessSpeedDegreesPerSecond: Double

    public var oneEuroEnabled: Bool
    /// Cutoff (Hz) while still. Lower = less jitter at rest, more lag.
    public var oneEuroMinCutoff: Double
    /// How fast the cutoff rises with speed (per degree/second).
    public var oneEuroBeta: Double
    /// Cutoff (Hz) for the speed estimate inside the One-Euro filter.
    public var oneEuroDerivativeCutoff: Double

    public init(
        kalmanEnabled: Bool = true,
        kalmanAccelerationNoise: Double = 0.5,
        outlierGateSigma: Double = 4,
        measurementNoiseFloorMM: Double = 0.3,
        adaptiveMeasurementNoise: Bool = true,
        stillnessLockDegrees: Double? = nil,
        stillnessSpeedDegreesPerSecond: Double = 3,
        oneEuroEnabled: Bool = true,
        oneEuroMinCutoff: Double = 0.8,
        oneEuroBeta: Double = 0.05,
        oneEuroDerivativeCutoff: Double = 1.0
    ) {
        self.kalmanEnabled = kalmanEnabled
        self.kalmanAccelerationNoise = kalmanAccelerationNoise
        self.outlierGateSigma = outlierGateSigma
        self.measurementNoiseFloorMM = measurementNoiseFloorMM
        self.adaptiveMeasurementNoise = adaptiveMeasurementNoise
        self.stillnessLockDegrees = stillnessLockDegrees
        self.stillnessSpeedDegreesPerSecond = stillnessSpeedDegreesPerSecond
        self.oneEuroEnabled = oneEuroEnabled
        self.oneEuroMinCutoff = oneEuroMinCutoff
        self.oneEuroBeta = oneEuroBeta
        self.oneEuroDerivativeCutoff = oneEuroDerivativeCutoff
    }

    /// No smoothing at all — raw measurements (for debugging).
    public static let off = SmoothingConfiguration(kalmanEnabled: false, adaptiveMeasurementNoise: false, oneEuroEnabled: false)
    /// Steadier picture, slightly more lag (e.g. watching video).
    public static let steady = SmoothingConfiguration(kalmanAccelerationNoise: 0.25, stillnessLockDegrees: 0.25,
                                                      oneEuroMinCutoff: 0.4, oneEuroBeta: 0.03)
    /// Lying still / winding down: rock-steady when still, gentle when moving.
    public static let relaxed = SmoothingConfiguration(kalmanAccelerationNoise: 0.1, stillnessLockDegrees: 0.5,
                                                       stillnessSpeedDegreesPerSecond: 4,
                                                       oneEuroMinCutoff: 0.3, oneEuroBeta: 0.02)
    /// Snappier, a bit more jitter (e.g. looking around a lot).
    public static let responsive = SmoothingConfiguration(kalmanAccelerationNoise: 1.5, oneEuroMinCutoff: 1.5, oneEuroBeta: 0.1)
}

/// Converts path-length changes (mm) into head angles (degrees).
/// Depends on the person, the glasses and where the phone sits, so save it
/// per user. Use `SonarPoseProcessor.calibrateYaw(knownDegrees:)` to fit it.
public struct SonarCalibration: Sendable, Codable, Equatable {
    /// Degrees of yaw per mm of (left − right) path difference. Sign included.
    /// Used for left turns, and for right turns too unless
    /// `yawRightDegreesPerMillimeter` is set. On device (VITURE Pro 2, phone
    /// ~65 cm in front) a degree of head turn was ~2 mm, i.e. ~0.5°/mm.
    public var yawDegreesPerMillimeter: Double
    /// Separate scale for right turns (negative yaw). Left and right scales
    /// differed by up to 30% on device. nil = same as `yawDegreesPerMillimeter`.
    public var yawRightDegreesPerMillimeter: Double?
    /// Degrees of pitch per mm of common-mode path change. Sign included.
    /// On device (phone propped in front) looking down shortened the path by
    /// 55–115 mm in 10 of 10 nods, so the sign is positive. The size assumes
    /// those nods were about 25°; calibrate for a better value.
    public var pitchDegreesPerMillimeter: Double

    public init(yawDegreesPerMillimeter: Double = 0.5, yawRightDegreesPerMillimeter: Double? = nil,
                pitchDegreesPerMillimeter: Double = 0.3) {
        self.yawDegreesPerMillimeter = yawDegreesPerMillimeter
        self.yawRightDegreesPerMillimeter = yawRightDegreesPerMillimeter
        self.pitchDegreesPerMillimeter = pitchDegreesPerMillimeter
    }

    /// Degrees per mm for a given (left − right) path difference.
    public func yawScale(forDifferenceMM diff: Double) -> Double {
        diff < 0 ? (yawRightDegreesPerMillimeter ?? yawDegreesPerMillimeter) : yawDegreesPerMillimeter
    }
}
