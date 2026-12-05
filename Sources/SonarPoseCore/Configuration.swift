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

    public init(
        leftFrequencies: [Int] = [19_000, 20_000],
        rightFrequencies: [Int] = [19_500, 20_500],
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
        yawAutoCenterTimeConstant: Double? = nil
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
    public var yawDegreesPerMillimeter: Double
    /// Degrees of pitch per mm of common-mode path change. Sign included.
    public var pitchDegreesPerMillimeter: Double

    public init(yawDegreesPerMillimeter: Double = 2.0, pitchDegreesPerMillimeter: Double = -2.0) {
        self.yawDegreesPerMillimeter = yawDegreesPerMillimeter
        self.pitchDegreesPerMillimeter = pitchDegreesPerMillimeter
    }
}
