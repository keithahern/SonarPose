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
    /// True while tracking is paused for a noise burst (e.g. a cough).
    public var isNoiseBurst: Bool = false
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
/// 3. Tones on each side are averaged (equal weights by default); tones fade
///    in and out of the average as their SNR crosses the threshold.
///    Noise bursts (coughs) pause tracking until they pass.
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
    /// Index just after the last analysed window, to measure a dropout.
    private var lastHopEnd: Int64?
    private var resumingFromDropout = false
    /// Time (s) missed in a dropout, not yet passed to the filters.
    private var dropoutGap = 0.0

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
    private var toneWeight: [Double]         // 0…1, ramps with validity
    /// Per side (m): how far changes of weight alone would have moved the average.
    private var handover = [0.0, 0.0]
    private var burst: NoiseBurstDetector
    private var inBurst = false
    /// Hops the trackers have missed (rolled back + held) during a burst.
    private var missedHops = 0
    /// Tracking state from recent hops. A burst is only detected a few hops
    /// after it starts, and those hops can slip a tone by a whole wavelength;
    /// on detection the trackers roll back to before the burst.
    private var history: [TrackingSnapshot] = []
    private let historyDepth: Int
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
        toneWeight = Array(repeating: 0, count: configuration.allFrequencies.count)
        let hop = Double(max(1, min(windowSize, Int((configuration.hopDuration * sampleRate).rounded())))) / sampleRate
        burst = NoiseBurstDetector(thresholdDB: configuration.noiseBurstThresholdDB, hopDuration: hop)
        historyDepth = configuration.noiseBurstThresholdDB == nil ? 0 : Int((0.07 / hop).rounded()) + 1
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
                if gap <= Int64(hopSize) {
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
                    // Up to 0.25 s the filters can coast across the gap, so the tones keep their phase.
                    // Counted from the last analysed window, so repeated dropouts add up.
                    let missed = lastHopEnd.map { Double(firstSampleIndex - $0) / sampleRate } ?? .infinity
                    resumingFromDropout = missed <= 0.25
                    for i in trackers.indices where !resumingFromDropout {
                        trackers[i].invalidate(); toneValid[i] = false; toneGoodCount[i] = 0; toneWeight[i] = 0
                    }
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
        if resumingFromDropout, let last = lastHopEnd {
            dropoutGap = max(0, Double(index + 1 - last - Int64(hopSize)) / sampleRate)
        }
        resumingFromDropout = false
        lastHopEnd = index + 1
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

        // Noise burst (cough, clap): phases are meaningless until it passes.
        // Hold everything, including the noise floor (a burst would inflate it
        // for over a second and make every tone look lost afterwards); then
        // each tone continues from its last phase.
        if burst.update(noiseDB: 20 * log10(max(m[toneCount].amplitude, 1e-12))) {
            if !inBurst {
                missedHops = 0
                if let before = history.first { restore(before); missedHops = history.count }
            }
            missedHops += 1
            inBurst = true
            history.removeAll(keepingCapacity: true)
            let held = max((noisePower ?? instantNoise).squareRoot(), 1e-9)
            return heldPose(time: t, measurements: m, noiseAmp: held)
        }
        // Back from a burst: the head kept moving while the trackers were held,
        // so predict across the whole gap (filters coast at their velocity),
        // or a turn during a cough can slip a tone by a wavelength.
        let gap = (inBurst ? Double(missedHops) * dt : 0) + dropoutGap
        dropoutGap = 0
        inBurst = false
        if historyDepth > 0 {
            if history.count >= historyDepth { history.removeFirst() }
            history.append(snapshot())
        }

        // Each reading is capped at 4× (6 dB) the floor: noise power is roughly
        // exponential, so this barely biases it (~2%), but the first hops of a
        // burst, before the detector fires, can no longer inflate it ~20 dB.
        let alpha = min(1, dt / 0.2)
        noisePower = noisePower.map { $0 + (min(instantNoise, 4 * $0) - $0) * alpha } ?? instantNoise
        let noiseAmp = max(noisePower!.squareRoot(), 1e-9)
        let floorM = smoothing.measurementNoiseFloorMM / 1000

        if smoothing.kalmanEnabled {
            diffFilter.predict(dt: dt + gap)
            commonFilter.predict(dt: dt + gap)
        }
        let haveState = diffFilter.isInitialized && commonFilter.isInitialized
        let vL = commonFilter.v + diffFilter.v / 2
        let vR = commonFilter.v - diffFilter.v / 2
        let estL = commonFilter.x + diffFilter.x / 2
        let estR = commonFilter.x - diffFilter.x / 2

        var toneDiag: [SonarDiagnostics.Tone] = []
        toneDiag.reserveCapacity(toneCount)
        var sumW = [0.0, 0.0], sumWD = [0.0, 0.0], sumW2V = [0.0, 0.0]
        var sumOldW = [0.0, 0.0], sumOldWD = [0.0, 0.0]   // the same readings with the previous hop's weights
        var bestSNR = [-200.0, -200.0]
        let fadeStep = cfg.toneFadeDuration > 0 ? dt / cfg.toneFadeDuration : 1

        for i in 0..<toneCount {
            let side = i < leftCount ? 0 : 1
            let amp = m[i].amplitude
            let snrDB = 20 * log10(max(amp, 1e-12) / noiseAmp)
            // Hysteresis: leaves below the threshold; rejoins after 3 hops at
            // least `toneJoinMarginDB` above it.
            if toneValid[i] {
                if snrDB < cfg.minimumSNRDB { toneValid[i] = false; toneGoodCount[i] = 0 }
            } else {
                toneGoodCount[i] = snrDB >= cfg.minimumSNRDB + cfg.toneJoinMarginDB ? toneGoodCount[i] + 1 : 0
                if toneGoodCount[i] >= 3 { toneValid[i] = true }
            }
            let valid = toneValid[i]
            // Fade the tone's weight towards 1 (valid) or 0, so joining or
            // leaving doesn't make the side average jump.
            let previousWeight = toneWeight[i]
            toneWeight[i] += max(-fadeStep, min(fadeStep, (valid ? 1 : 0) - toneWeight[i]))
            bestSNR[side] = max(bestSNR[side], snrDB)
            let velocity = smoothing.kalmanEnabled ? (side == 0 ? vL : vR) : 0
            let rebaseTarget: Double? = haveState ? (side == 0 ? estL : estR) : nil
            let d = trackers[i].update(phase: m[i].phase, valid: valid, velocity: velocity,
                                       dt: dt + gap, rebaseTo: rebaseTarget, rebaseShift: handover[side],
                                       continuous: !cfg.rebaseReturningTones,
                                       snrDB: snrDB, pauseSNRDB: cfg.tonePauseSNRDB)
            if toneWeight[i] > 0 || previousWeight > 0 {
                let sigmaPhase = max(noiseAmp / max(amp, 1e-12), 0.002)
                let sigma = sigmaPhase * trackers[i].wavelength / (2 * .pi)
                let base = cfg.toneWeighting == .snr ? 1 / (sigma * sigma) : 1
                let w = toneWeight[i] * base
                sumW[side] += w
                sumWD[side] += w * d
                sumOldW[side] += previousWeight * base
                sumOldWD[side] += previousWeight * base * d
                sumW2V[side] += w * w * sigma * sigma
            }
            toneDiag.append(.init(frequency: m[i].frequency, side: side == 0 ? .left : .right,
                                  levelDB: 20 * log10(max(amp, 1e-12)), snrDB: snrDB,
                                  isValid: valid, displacementMM: d * 1000))
        }

        // Tones end up whole wavelengths apart after echoes, so a tone joining or leaving would move the
        // average although the head is still. Take out the part of the change that comes from the weights.
        for side in 0..<2 where sumOldW[side] > 0 && sumW[side] > 0 {
            handover[side] += sumWD[side] / sumW[side] - sumOldWD[side] / sumOldW[side]
        }
        let haveMeasurement = sumW[0] > 0 && sumW[1] > 0
        var rawDiffMM = lastRawDiffMM
        if haveMeasurement {
            let L = sumWD[0] / sumW[0] - handover[0], R = sumWD[1] / sumW[1] - handover[1]
            // Variance of a weighted mean: Σw²σ² / (Σw)².
            let varL = sumW2V[0] / (sumW[0] * sumW[0]) + floorM * floorM
            let varR = sumW2V[1] / (sumW[1] * sumW[1]) + floorM * floorM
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
        let rawYaw = cal.yawScale(forDifferenceMM: rawDiffMM - diffZeroMM) * (rawDiffMM - diffZeroMM)
        let yawScale = cal.yawScale(forDifferenceMM: diffMM)
        var yaw = yawScale * diffMM
        var pitch = cal.pitchDegreesPerMillimeter * commonMM
        var yawVel = yawScale * diffFilter.v * 1000
        var pitchVel = cal.pitchDegreesPerMillimeter * (commonFilter.v - driftRate) * 1000
        if smoothing.oneEuroEnabled {
            // Predict with the slope of the smoothed angle. The Kalman speed is much noisier, and
            // 30 ms of it put back nearly all the jitter the smoothing had removed.
            let lastYaw = yawSmoother.value, lastPitch = pitchSmoother.value
            yaw = yawSmoother.filter(yaw, dt: dt)
            pitch = pitchSmoother.filter(pitch, dt: dt)
            yawVel = (yaw - (lastYaw ?? yaw)) / (dt + gap)
            pitchVel = (pitch - (lastPitch ?? pitch)) / (dt + gap)
        }
        if smoothing.stillnessLockDegrees != nil {
            let yawSpeed = yawScale * slowDiffVelocity * 1000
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

extension SonarPoseProcessor {
    /// The previous pose, re-stamped, with zero velocity (no extrapolation).
    fileprivate func snapshot() -> TrackingSnapshot {
        TrackingSnapshot(trackers: trackers, diffFilter: diffFilter, commonFilter: commonFilter,
                         yawSmoother: yawSmoother, pitchSmoother: pitchSmoother,
                         driftRate: driftRate, driftOffset: driftOffset, lastRawDiffMM: lastRawDiffMM,
                         noisePower: noisePower, toneValid: toneValid, toneGoodCount: toneGoodCount,
                         toneWeight: toneWeight, handover: handover, slowDiffVelocity: slowDiffVelocity,
                         slowCommonVelocity: slowCommonVelocity, yawLock: yawLock, pitchLock: pitchLock)
    }

    fileprivate func restore(_ s: TrackingSnapshot) {
        trackers = s.trackers; diffFilter = s.diffFilter; commonFilter = s.commonFilter
        yawSmoother = s.yawSmoother; pitchSmoother = s.pitchSmoother
        driftRate = s.driftRate; driftOffset = s.driftOffset; lastRawDiffMM = s.lastRawDiffMM
        noisePower = s.noisePower; toneValid = s.toneValid; toneGoodCount = s.toneGoodCount
        toneWeight = s.toneWeight; handover = s.handover; slowDiffVelocity = s.slowDiffVelocity
        slowCommonVelocity = s.slowCommonVelocity; yawLock = s.yawLock; pitchLock = s.pitchLock
    }

    fileprivate func heldPose(time t: Double, measurements m: [ToneMeasurement], noiseAmp: Double) -> HeadPose {
        var pose = latestPose ?? HeadPose(timestamp: t, yaw: 0, pitch: 0, quality: 0, isTracking: false)
        pose.timestamp = t
        pose.yawVelocity = 0
        pose.pitchVelocity = 0
        latestPose = pose
        if var d = latestDiagnostics {
            d.timestamp = t
            d.noiseLevelDB = 20 * log10(noiseAmp)
            d.isNoiseBurst = true
            for i in d.tones.indices where i < m.count {
                d.tones[i].levelDB = 20 * log10(max(m[i].amplitude, 1e-12))
                d.tones[i].snrDB = 20 * log10(max(m[i].amplitude, 1e-12) / noiseAmp)
            }
            latestDiagnostics = d
        }
        return pose
    }
}

struct TrackingSnapshot {
    var trackers: [PhaseTracker]
    var diffFilter, commonFilter: ConstantVelocityKalman
    var yawSmoother, pitchSmoother: OneEuroFilter
    var driftRate, driftOffset, lastRawDiffMM: Double
    var noisePower: Double?
    var toneValid: [Bool]
    var toneGoodCount: [Int]
    var toneWeight: [Double]
    var handover: [Double]
    var slowDiffVelocity, slowCommonVelocity: Double
    var yawLock, pitchLock: StillnessLock
}

/// Detects broadband noise bursts from the noise bin: the median level over
/// the last 50 ms exceeds the median over the last 2 s by `thresholdDB`.
/// Single readings of the noise bin swing by ~30 dB, hence the medians.
struct NoiseBurstDetector {
    let thresholdDB: Double?
    private let shortCount: Int
    private let longCount: Int
    private let holdCount: Int
    private var short: [Double] = []
    private var long: [Double] = []
    private var hold = 0

    init(thresholdDB: Double?, hopDuration: Double) {
        self.thresholdDB = thresholdDB
        shortCount = max(1, Int((0.05 / hopDuration).rounded()))
        longCount = max(10, Int((2.0 / hopDuration).rounded()))
        holdCount = max(1, Int((0.1 / hopDuration).rounded()))   // stay paused 100 ms after
    }

    mutating func update(noiseDB: Double) -> Bool {
        guard let thresholdDB else { return false }
        short.append(noiseDB)
        if short.count > shortCount { short.removeFirst() }
        var isBurst = false
        if long.count >= longCount / 4 {
            isBurst = Self.median(short) > Self.median(long) + thresholdDB
        }
        if !isBurst {
            long.append(noiseDB)               // keep bursts out of the baseline
            if long.count > longCount { long.removeFirst() }
        }
        if isBurst { hold = holdCount } else if hold > 0 { hold -= 1; isBurst = true }
        return isBurst
    }

    static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}

/// Unwraps one tone's phase into a continuous path-length change.
struct PhaseTracker {
    let wavelength: Double
    private var lastPhase: Double?
    private var unwrapped = 0.0   // radians
    private var offset = 0.0      // metres, from re-alignment
    private var wasValid = false
    private var paused = false
    private var resumeCount = 0        // consecutive hops above the resume level
    private var sideAtPause: Double?   // side estimate (m) when paused
    /// Last reading while the tone was valid. Later hops, up to the pause, may be noise.
    private var lastGood: (phase: Double, unwrapped: Double, side: Double?)?

    init(wavelength: Double) { self.wavelength = wavelength }

    /// Current path-length change in metres.
    var displacement: Double { -unwrapped / (2 * .pi) * wavelength + offset }

    mutating func invalidate() {
        wasValid = false
        lastPhase = nil
        paused = false
        sideAtPause = nil
        lastGood = nil
    }

    /// - velocity: predicted path-length rate (m/s) to guide unwrapping.
    /// - rebaseTo: side estimate (m) to align to when the tone (re)appears.
    /// - rebaseShift: added to `rebaseTo` when aligning (m).
    /// - continuous: keep unwrapping while the tone is weak, instead of
    ///   pausing and re-aligning it to the other tones when it returns.
    /// - snrDB / pauseSNRDB: (continuous mode) pause below pauseSNRDB, resume
    ///   3 dB above it. On resume the phase step is unwrapped around the
    ///   side's movement during the pause (from `rebaseTo`), so the tone
    ///   keeps its own offset but lands on the right cycle.
    mutating func update(phase: Double, valid: Bool, velocity: Double, dt: Double,
                         rebaseTo: Double?, rebaseShift: Double = 0, continuous: Bool = false,
                         snrDB: Double = .infinity, pauseSNRDB: Double = -.infinity) -> Double {
        if continuous && lastPhase != nil {
            if paused {
                // Noise alone sometimes reads a few dB "SNR": need 4 hops in a
                // row (20 ms) above the resume level before trusting the phase.
                resumeCount = snrDB >= pauseSNRDB + 3 ? resumeCount + 1 : 0
                guard resumeCount >= 4 else { return displacement }
                paused = false
                resumeCount = 0
                var movedM = 0.0
                if let before = sideAtPause, let now = rebaseTo { movedM = now - before }
                let predicted = -2 * .pi * (movedM + velocity * dt) / wavelength
                var d = phase - lastPhase! - predicted
                d -= 2 * .pi * (d / (2 * .pi)).rounded()
                unwrapped += d + predicted
                lastPhase = phase
                wasValid = valid
                return displacement
            }
            if snrDB < pauseSNRDB {
                paused = true
                sideAtPause = rebaseTo
                if let good = lastGood {
                    lastPhase = good.phase
                    unwrapped = good.unwrapped
                    sideAtPause = good.side
                }
                wasValid = false
                return displacement
            }
            let predicted = -2 * .pi * velocity * dt / wavelength
            var d = phase - lastPhase! - predicted
            d -= 2 * .pi * (d / (2 * .pi)).rounded()
            unwrapped += d + predicted
            lastPhase = phase
            wasValid = valid
            if valid { lastGood = (phase, unwrapped, rebaseTo) }
            return displacement
        }
        guard valid else {
            wasValid = false
            return displacement
        }
        if !wasValid || lastPhase == nil {
            // (Re)acquire: continue from where the other tones say we are.
            lastPhase = phase
            if let target = rebaseTo {
                offset += target + rebaseShift - displacement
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
