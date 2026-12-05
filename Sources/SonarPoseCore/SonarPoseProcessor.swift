import Foundation

/// Live measurements for tuning and debugging UIs.
public struct SonarDiagnostics: Sendable {
    public enum Side: String, Sendable { case left, right }

    public struct Tone: Sendable, Identifiable {
        public var frequency: Int
        public var side: Side
        public var levelDB: Double
        public var snrDB: Double
        public var isValid: Bool
        /// Path-length change for this tone alone (mm).
        public var displacementMM: Double
        public var id: Int { frequency }
    }

    public var timestamp: Double
    public var tones: [Tone]
    public var noiseLevelDB: Double
    /// Unfiltered left − right path difference (mm), relative to centre.
    public var rawDifferenceMM: Double
    /// Kalman-filtered left − right path difference (mm), relative to centre.
    public var filteredDifferenceMM: Double
    /// Drift-corrected common-mode path change (mm), relative to centre.
    public var commonMM: Double
    /// Estimated clock-drift rate (mm/s) being removed from pitch.
    public var driftRateMMPerSecond: Double
    public var rawYawDegrees: Double
    public var yawDegrees: Double
    public var pitchDegrees: Double
    /// Measurements thrown out as outliers since start.
    public var rejectedMeasurements: Int
    public var quality: Double
    public var isTracking: Bool
}

/// Turns microphone samples into head poses. Platform-independent and
/// single-threaded: call it from one queue. `SonarHeadTracker` (iOS) wraps it
/// with the audio engine; you can also feed it recorded audio for testing.
///
/// Pipeline per 5 ms hop:
/// 1. Hann-windowed lock-in measures every tone's amplitude/phase + a noise bin.
/// 2. Each tone's phase is unwrapped with help from the predicted velocity
///    (resists cycle slips during fast turns) and converted to path length.
/// 3. Tones on each side are averaged, weighted by SNR; weak tones are dropped
///    and re-aligned when they come back.
/// 4. Kalman filters (left−right → yaw, common → pitch) weight by SNR, gate
///    outliers, and estimate velocity for prediction.
/// 5. Clock drift is removed from the common mode; angles are calibrated,
///    recentred and finally One-Euro filtered.
public final class SonarPoseProcessor {
    public let sampleRate: Double
    public private(set) var configuration: SonarConfiguration

    public private(set) var latestPose: HeadPose?
    public private(set) var latestDiagnostics: SonarDiagnostics?

    private let bank: ToneBank
    private let windowSize: Int
    private let hopSize: Int
    private let leftCount: Int
    private let toneCount: Int

    // Sliding window
    private var ring: [Float]
    private var ringPos = 0
    private var filled = 0
    private var hopCounter = 0
    private var nextIndex: Int64?

    // Tracking
    private var trackers: [PhaseTracker]
    private var diffFilter: ConstantVelocityKalman
    private var commonFilter: ConstantVelocityKalman
    private var yawSmoother: OneEuroFilter
    private var pitchSmoother: OneEuroFilter
    private var driftRate = 0.0     // m/s
    private var driftOffset = 0.0   // m
    private var diffZeroMM = 0.0
    private var commonZeroMM = 0.0
    private var lastRawDiffMM = 0.0
    private var lastValidTime: Double?
    private var startTime: Double?
    private var rejected = 0
    private var noisePower: Double?
    private var toneValid: [Bool]
    private var toneGoodCount: [Int]
    private var slowDiffVelocity = 0.0     // m/s, ~0.15 s average (stillness detection)
    private var slowCommonVelocity = 0.0
    private var learnedDiffVariance = 0.0
    private var learnedCommonVariance = 0.0
    private var yawLock: StillnessLock
    private var pitchLock: StillnessLock

    public init(configuration: SonarConfiguration, sampleRate: Double) {
        precondition(!configuration.leftFrequencies.isEmpty && !configuration.rightFrequencies.isEmpty,
                     "Need at least one tone per side")
        self.configuration = configuration
        self.sampleRate = sampleRate
        windowSize = max(16, Int((configuration.windowDuration * sampleRate).rounded()))
        hopSize = max(1, min(windowSize, Int((configuration.hopDuration * sampleRate).rounded())))
        leftCount = configuration.leftFrequencies.count
        toneCount = configuration.allFrequencies.count
        bank = ToneBank(frequencies: configuration.allFrequencies + [configuration.resolvedNoiseFrequency],
                        sampleRate: sampleRate, windowSize: windowSize)
        ring = Array(repeating: 0, count: windowSize)
        toneValid = Array(repeating: false, count: configuration.allFrequencies.count)
        toneGoodCount = Array(repeating: 0, count: configuration.allFrequencies.count)
        trackers = configuration.allFrequencies.map {
            PhaseTracker(wavelength: configuration.speedOfSound / Double($0))
        }
        let s = configuration.smoothing
        diffFilter = ConstantVelocityKalman(accelerationNoise: s.kalmanAccelerationNoise, gateSigma: s.outlierGateSigma)
        commonFilter = ConstantVelocityKalman(accelerationNoise: s.kalmanAccelerationNoise, gateSigma: s.outlierGateSigma)
        yawSmoother = OneEuroFilter(minCutoff: s.oneEuroMinCutoff, beta: s.oneEuroBeta, derivativeCutoff: s.oneEuroDerivativeCutoff)
        pitchSmoother = OneEuroFilter(minCutoff: s.oneEuroMinCutoff, beta: s.oneEuroBeta, derivativeCutoff: s.oneEuroDerivativeCutoff)
        yawLock = StillnessLock(threshold: s.stillnessLockDegrees ?? 0, stillSpeed: s.stillnessSpeedDegreesPerSecond)
        pitchLock = StillnessLock(threshold: s.stillnessLockDegrees ?? 0, stillSpeed: s.stillnessSpeedDegreesPerSecond)
    }

    // MARK: - Public controls

    /// Make the current head direction "straight ahead".
    public func recenter() {
        diffZeroMM = diffFilter.x * 1000
        commonZeroMM = (commonFilter.x - driftOffset) * 1000
        yawSmoother.reset(to: 0)
        pitchSmoother.reset(to: 0)
        yawLock.reset(to: 0)
        pitchLock.reset(to: 0)
    }

    public var calibration: SonarCalibration {
        get { configuration.calibration }
        set {
            configuration.calibration = newValue
            yawSmoother.reset()
            pitchSmoother.reset()
            yawLock.reset()
            pitchLock.reset()
        }
    }

    /// Live smoothing changes (e.g. from a settings slider).
    public func updateSmoothing(_ smoothing: SmoothingConfiguration) {
        configuration.smoothing = smoothing
        diffFilter.accelerationNoise = smoothing.kalmanAccelerationNoise
        diffFilter.gateSigma = smoothing.outlierGateSigma
        commonFilter.accelerationNoise = smoothing.kalmanAccelerationNoise
        commonFilter.gateSigma = smoothing.outlierGateSigma
        yawSmoother.minCutoff = smoothing.oneEuroMinCutoff
        yawSmoother.beta = smoothing.oneEuroBeta
        yawSmoother.derivativeCutoff = smoothing.oneEuroDerivativeCutoff
        pitchSmoother.minCutoff = smoothing.oneEuroMinCutoff
        pitchSmoother.beta = smoothing.oneEuroBeta
        pitchSmoother.derivativeCutoff = smoothing.oneEuroDerivativeCutoff
        yawLock.threshold = smoothing.stillnessLockDegrees ?? 0
        yawLock.stillSpeed = smoothing.stillnessSpeedDegreesPerSecond
        pitchLock.threshold = smoothing.stillnessLockDegrees ?? 0
        pitchLock.stillSpeed = smoothing.stillnessSpeedDegreesPerSecond
        if smoothing.stillnessLockDegrees == nil { yawLock.reset(); pitchLock.reset() }
    }

    /// Calibrate yaw: recenter while facing forward, then turn your head to a
    /// known angle (e.g. look at a mark 30° to the left = +30) and call this.
    /// Returns false if the head hasn't moved enough to calibrate.
    @discardableResult
    public func calibrateYaw(knownDegrees: Double) -> Bool {
        let delta = diffFilter.x * 1000 - diffZeroMM
        guard abs(delta) > 1, knownDegrees != 0 else { return false }
        calibration.yawDegreesPerMillimeter = knownDegrees / delta
        return true
    }

    /// Calibrate pitch the same way (looking up = positive degrees).
    @discardableResult
    public func calibratePitch(knownDegrees: Double) -> Bool {
        let delta = (commonFilter.x - driftOffset) * 1000 - commonZeroMM
        guard abs(delta) > 1, knownDegrees != 0 else { return false }
        calibration.pitchDegreesPerMillimeter = knownDegrees / delta
        return true
    }

    /// Sage–Husa style estimate of the true measurement variance:
    /// E[innovation²] = P_prior + R. Learned only while the head is (nearly)
    /// still, so turning (model mismatch) isn't mistaken for noise.
    private func learnNoise(_ learned: inout Double, filter: ConstantVelocityKalman,
                            usedVariance: Double, speed: Double, dt: Double, enabled: Bool) {
        guard enabled, abs(speed) < 0.002 else { return }   // < 2 mm/s ≈ 4°/s
        let priorP = filter.lastInnovationVariance - usedVariance
        let sample = max(filter.lastInnovation * filter.lastInnovation - priorP, 0)
        learned += (sample - learned) * min(1, dt / 3)       // ~3 s memory
    }

    /// Pose extrapolated to `time` (host clock).
    public func pose(at time: Double) -> HeadPose? {
        latestPose?.predicted(to: time, maxInterval: configuration.maxPredictionInterval)
    }

    // MARK: - Processing

    /// Feed mono microphone samples.
    /// - Parameters:
    ///   - firstSampleIndex: absolute index of `samples[0]` on the input sample
    ///     clock. Must increase continuously; jumps are treated as dropouts.
    ///   - firstSampleHostTime: host-clock time (s) of `samples[0]`.
    /// - Returns: poses produced by this call (one per hop).
    @discardableResult
    public func process(_ samples: UnsafeBufferPointer<Float>, firstSampleIndex: Int64,
                        firstSampleHostTime: Double) -> [HeadPose] {
        var poses: [HeadPose] = []
        var startOffset = 0

        if let expected = nextIndex {
            if firstSampleIndex > expected {
                let gap = firstSampleIndex - expected
                if gap <= Int64(windowSize * 4) {
                    // Short dropout: fill with silence, keep phase lock.
                    for g in 0..<Int(gap) {
                        let idx = expected + Int64(g)
                        let t = firstSampleHostTime + Double(idx - firstSampleIndex) / sampleRate
                        if let p = push(0, index: idx, time: t) { poses.append(p) }
                    }
                } else {
                    // Long dropout: restart the window; tones re-align on return.
                    filled = 0
                    hopCounter = 0
                    nextIndex = firstSampleIndex
                    for i in trackers.indices { trackers[i].invalidate(); toneValid[i] = false; toneGoodCount[i] = 0 }
                }
            } else if firstSampleIndex < expected {
                startOffset = Int(min(Int64(samples.count), expected - firstSampleIndex)) // overlap: skip
            }
        } else {
            nextIndex = firstSampleIndex
        }

        for i in startOffset..<samples.count {
            let idx = firstSampleIndex + Int64(i)
            let t = firstSampleHostTime + Double(i) / sampleRate
            if let p = push(samples[i], index: idx, time: t) { poses.append(p) }
        }
        return poses
    }

    /// Convenience for arrays (tests, offline analysis).
    @discardableResult
    public func process(_ samples: [Float], firstSampleIndex: Int64, firstSampleHostTime: Double) -> [HeadPose] {
        samples.withUnsafeBufferPointer {
            process($0, firstSampleIndex: firstSampleIndex, firstSampleHostTime: firstSampleHostTime)
        }
    }

    private func push(_ x: Float, index: Int64, time: Double) -> HeadPose? {
        ring[ringPos] = x
        ringPos = (ringPos + 1) % windowSize
        filled = min(filled + 1, windowSize)
        hopCounter += 1
        nextIndex = index + 1
        guard hopCounter >= hopSize, filled == windowSize else { return nil }
        hopCounter = 0
        let start = index + 1 - Int64(windowSize)
        let pos = ringPos
        let ringCopy = ring
        let measurements = bank.measure(startIndex: start) { k in ringCopy[(pos + k) % self.windowSize] }
        return analyze(measurements, time: time + 1 / sampleRate)
    }

    private func analyze(_ m: [ToneMeasurement], time t: Double) -> HeadPose {
        let cfg = configuration
        let smoothing = cfg.smoothing
        let dt = Double(hopSize) / sampleRate
        if startTime == nil { startTime = t }

        // Noise floor: averaged over ~200 ms so one noisy hop can't fake a
        // dropout (each dropout/re-acquire would add a small permanent error).
        let instantNoise = m[toneCount].amplitude * m[toneCount].amplitude
        let alpha = min(1, dt / 0.2)
        noisePower = noisePower.map { $0 + (instantNoise - $0) * alpha } ?? instantNoise
        let noiseAmp = max(noisePower!.squareRoot(), 1e-9)
        let floorM = smoothing.measurementNoiseFloorMM / 1000

        if smoothing.kalmanEnabled {
            diffFilter.predict(dt: dt)
            commonFilter.predict(dt: dt)
        }
        let haveState = diffFilter.isInitialized && commonFilter.isInitialized
        let vL = commonFilter.v + diffFilter.v / 2
        let vR = commonFilter.v - diffFilter.v / 2
        let estL = commonFilter.x + diffFilter.x / 2
        let estR = commonFilter.x - diffFilter.x / 2

        var toneDiag: [SonarDiagnostics.Tone] = []
        toneDiag.reserveCapacity(toneCount)
        var sumW = [0.0, 0.0], sumWD = [0.0, 0.0]
        var bestSNR = [-200.0, -200.0]

        for i in 0..<toneCount {
            let side = i < leftCount ? 0 : 1
            let amp = m[i].amplitude
            let snrDB = 20 * log10(max(amp, 1e-12) / noiseAmp)
            // Hysteresis: must be good for 3 hops to join, drops 4 dB below threshold.
            if toneValid[i] {
                if snrDB < cfg.minimumSNRDB - 4 { toneValid[i] = false; toneGoodCount[i] = 0 }
            } else {
                toneGoodCount[i] = snrDB >= cfg.minimumSNRDB ? toneGoodCount[i] + 1 : 0
                if toneGoodCount[i] >= 3 { toneValid[i] = true }
            }
            let valid = toneValid[i]
            bestSNR[side] = max(bestSNR[side], snrDB)
            let velocity = smoothing.kalmanEnabled ? (side == 0 ? vL : vR) : 0
            let rebaseTarget: Double? = haveState ? (side == 0 ? estL : estR) : nil
            let d = trackers[i].update(phase: m[i].phase, valid: valid, velocity: velocity,
                                       dt: dt, rebaseTo: rebaseTarget)
            if valid {
                let sigmaPhase = max(noiseAmp / max(amp, 1e-12), 0.002)
                let sigma = sigmaPhase * trackers[i].wavelength / (2 * .pi)
                let w = 1 / (sigma * sigma)
                sumW[side] += w
                sumWD[side] += w * d
            }
            toneDiag.append(.init(frequency: m[i].frequency, side: side == 0 ? .left : .right,
                                  levelDB: 20 * log10(max(amp, 1e-12)), snrDB: snrDB,
                                  isValid: valid, displacementMM: d * 1000))
        }

        let haveMeasurement = sumW[0] > 0 && sumW[1] > 0
        var rawDiffMM = lastRawDiffMM
        if haveMeasurement {
            let L = sumWD[0] / sumW[0], R = sumWD[1] / sumW[1]
            let varL = 1 / sumW[0] + floorM * floorM
            let varR = 1 / sumW[1] + floorM * floorM
            let diff = L - R, common = (L + R) / 2
            rawDiffMM = diff * 1000
            lastRawDiffMM = rawDiffMM
            if smoothing.kalmanEnabled {
                var varDiff = varL + varR
                var varCommon = (varL + varR) / 4
                if smoothing.adaptiveMeasurementNoise {
                    varDiff = max(varDiff, learnedDiffVariance)
                    varCommon = max(varCommon, learnedCommonVariance)
                }
                if diffFilter.update(measurement: diff, variance: varDiff) {
                    learnNoise(&learnedDiffVariance, filter: diffFilter, usedVariance: varDiff,
                               speed: slowDiffVelocity, dt: dt, enabled: smoothing.adaptiveMeasurementNoise)
                } else { rejected += 1 }
                if commonFilter.update(measurement: common, variance: varCommon) {
                    learnNoise(&learnedCommonVariance, filter: commonFilter, usedVariance: varCommon,
                               speed: slowCommonVelocity - driftRate, dt: dt, enabled: smoothing.adaptiveMeasurementNoise)
                } else { rejected += 1 }
            } else {
                diffFilter.reset(position: diff, variance: varL + varR)
                commonFilter.reset(position: common, variance: (varL + varR) / 4)
            }
            lastValidTime = t
        }

        // Averaged speeds: instantaneous Kalman velocity is too noisy to decide "still".
        let speedAlpha = min(1, dt / 0.15)
        slowDiffVelocity += (diffFilter.v - slowDiffVelocity) * speedAlpha
        slowCommonVelocity += (commonFilter.v - slowCommonVelocity) * speedAlpha

        // Clock drift shows up as a steady common-mode slope; track and remove it.
        // Converge fast at start-up, then settle to the configured time constant.
        let elapsed = t - (startTime ?? t)
        let tau = max(min(cfg.pitchDriftTimeConstant, 0.5 + elapsed), dt)
        driftRate += (commonFilter.v - driftRate) * dt / tau
        driftOffset += driftRate * dt

        var diffMM = diffFilter.x * 1000
        if let lazy = cfg.yawAutoCenterTimeConstant, lazy > 0 {
            diffZeroMM += (diffMM - diffZeroMM) * dt / lazy
        }
        diffMM -= diffZeroMM
        let commonMM = (commonFilter.x - driftOffset) * 1000 - commonZeroMM

        let cal = cfg.calibration
        let rawYaw = cal.yawDegreesPerMillimeter * (rawDiffMM - diffZeroMM)
        var yaw = cal.yawDegreesPerMillimeter * diffMM
        var pitch = cal.pitchDegreesPerMillimeter * commonMM
        if smoothing.oneEuroEnabled {
            yaw = yawSmoother.filter(yaw, dt: dt)
            pitch = pitchSmoother.filter(pitch, dt: dt)
        }
        let yawVel = cal.yawDegreesPerMillimeter * diffFilter.v * 1000
        let pitchVel = cal.pitchDegreesPerMillimeter * (commonFilter.v - driftRate) * 1000
        if smoothing.stillnessLockDegrees != nil {
            let yawSpeed = cal.yawDegreesPerMillimeter * slowDiffVelocity * 1000
            let pitchSpeed = cal.pitchDegreesPerMillimeter * (slowCommonVelocity - driftRate) * 1000
            yaw = yawLock.filter(yaw, speed: yawSpeed, dt: dt)
            pitch = pitchLock.filter(pitch, speed: pitchSpeed, dt: dt)
        }

        // A held (locked) output must not be extrapolated by prediction.
        let lockOn = smoothing.stillnessLockDegrees != nil
        let yawVelOut = lockOn && yawLock.isHolding ? 0 : yawVel
        let pitchVelOut = lockOn && pitchLock.isHolding ? 0 : pitchVel
        let quality = max(0, min(1, (min(bestSNR[0], bestSNR[1]) - cfg.minimumSNRDB) / 20))
        let tracking = lastValidTime.map { t - $0 < 0.25 } ?? false

        let deg = Double.pi / 180
        let pose = HeadPose(timestamp: t, yaw: yaw * deg, pitch: pitch * deg, roll: 0,
                            yawVelocity: tracking ? yawVelOut * deg : 0,
                            pitchVelocity: tracking ? pitchVelOut * deg : 0,
                            quality: tracking ? quality : 0, isTracking: tracking)
        latestPose = pose
        latestDiagnostics = SonarDiagnostics(
            timestamp: t, tones: toneDiag, noiseLevelDB: 20 * log10(noiseAmp),
            rawDifferenceMM: rawDiffMM - diffZeroMM, filteredDifferenceMM: diffMM,
            commonMM: commonMM, driftRateMMPerSecond: driftRate * 1000,
            rawYawDegrees: rawYaw, yawDegrees: yaw, pitchDegrees: pitch,
            rejectedMeasurements: rejected, quality: pose.quality, isTracking: tracking)
        return pose
    }
}

/// Unwraps one tone's phase into a continuous path-length change.
struct PhaseTracker {
    let wavelength: Double
    private var lastPhase: Double?
    private var unwrapped = 0.0   // radians
    private var offset = 0.0      // metres, from re-alignment
    private var wasValid = false

    init(wavelength: Double) { self.wavelength = wavelength }

    /// Current path-length change in metres.
    var displacement: Double { -unwrapped / (2 * .pi) * wavelength + offset }

    mutating func invalidate() {
        wasValid = false
        lastPhase = nil
    }

    /// - velocity: predicted path-length rate (m/s) to guide unwrapping.
    /// - rebaseTo: side estimate (m) to align to when the tone (re)appears.
    mutating func update(phase: Double, valid: Bool, velocity: Double, dt: Double,
                         rebaseTo: Double?) -> Double {
        guard valid else {
            wasValid = false
            return displacement
        }
        if !wasValid || lastPhase == nil {
            // (Re)acquire: continue from where the other tones say we are.
            lastPhase = phase
            if let target = rebaseTo {
                offset += target - displacement
            }
            wasValid = true
            return displacement
        }
        // Expected phase change from the predicted motion; unwrap around it.
        let predicted = -2 * .pi * velocity * dt / wavelength
        var d = phase - lastPhase! - predicted
        d -= 2 * .pi * (d / (2 * .pi)).rounded()
        unwrapped += d + predicted
        lastPhase = phase
        return displacement
    }
}
