import XCTest
@testable import SonarPoseCore

final class ToneBankTests: XCTestCase {
    func testMeasuresAmplitudeAndPhaseExactly() {
        let fs = 48_000.0
        let bank = ToneBank(frequencies: [19_000, 20_500], sampleRate: fs, windowSize: 480)
        let start: Int64 = 123_456_789
        let theta = 0.7
        let m = bank.measure(startIndex: start) { k in
            let n = Double(start + Int64(k))
            return Float(0.25 * cos(2 * .pi * 19_000 * n / fs + theta))
        }
        XCTAssertEqual(m[0].amplitude, 0.25, accuracy: 1e-4)
        XCTAssertEqual(m[0].phase, theta, accuracy: 1e-3)
        XCTAssertLessThan(m[1].amplitude, 1e-5, "neighbouring tone must not leak")
    }

    func testDefaultNoiseBinIsClearOfTones() {
        let cfg = SonarConfiguration()
        let noise = cfg.resolvedNoiseFrequency
        for f in cfg.allFrequencies { XCTAssertGreaterThanOrEqual(abs(f - noise), 300) }
        XCTAssertEqual(noise % 100, 0)
    }

    func testAudibleContentDoesNotLeakIntoTones() {
        let fs = 48_000.0
        let bank = ToneBank(frequencies: [19_000], sampleRate: fs, windowSize: 480)
        // Loud 1 kHz + 5 kHz "soundtrack", no tone.
        let m = bank.measure(startIndex: 0) { k in
            let t = Double(k) / fs
            return Float(0.5 * sin(2 * .pi * 1_000 * t) + 0.3 * sin(2 * .pi * 5_037 * t))
        }
        XCTAssertLessThan(20 * log10(m[0].amplitude / 0.5), -60)
    }
}

final class FilterTests: XCTestCase {
    func testOneEuroReducesJitterAtRest() {
        var rng = SplitMix64(state: 7)
        var f = OneEuroFilter(minCutoff: 0.8, beta: 0.05, derivativeCutoff: 1)
        var raw: [Double] = [], out: [Double] = []
        for _ in 0..<2_000 {
            let x = rng.gaussian()
            raw.append(x)
            out.append(f.filter(x, dt: 0.005))
        }
        XCTAssertLessThan(standardDeviation(Array(out[200...])), standardDeviation(raw) / 4)
    }

    func testKalmanRejectsSingleOutlierButReacquiresStep() {
        var k = ConstantVelocityKalman(accelerationNoise: 0.5, gateSigma: 4, maxConsecutiveRejections: 20)
        for _ in 0..<100 { k.predict(dt: 0.005); k.update(measurement: 0, variance: 1e-8) }
        k.predict(dt: 0.005)
        XCTAssertFalse(k.update(measurement: 0.017, variance: 1e-8), "one-sample cycle slip rejected")
        XCTAssertEqual(k.x, 0, accuracy: 1e-4)
        for _ in 0..<30 { k.predict(dt: 0.005); k.update(measurement: 0.05, variance: 1e-8) }
        XCTAssertEqual(k.x, 0.05, accuracy: 1e-3, "persistent change is accepted")
    }
}

final class ProcessorTests: XCTestCase {
    let config = SonarConfiguration()

    func testStillHeadJitterIsDamped() {
        var sim = MicSimulator(configuration: config)
        sim.noiseSigma = 0.01          // poor SNR
        sim.pathJitterMetres = 0.0003  // 0.3 mm body micro-movement
        let samples = sim.render(duration: 4, yawDegrees: { _ in 0 })
        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        let run = runProcessor(processor, samples: samples)

        let settled = run.poses.filter { $0.timestamp > 1 }
        let smoothed = settled.map(\.yawDegrees)
        let raw = run.rawYaw.filter { $0.t > 1 }.map(\.deg)
        let smoothStd = standardDeviation(smoothed)
        let rawStd = standardDeviation(raw)
        print(String(format: "still head: raw yaw std %.3f°, smoothed %.3f° (×%.1f quieter)",
                     rawStd, smoothStd, rawStd / max(smoothStd, 1e-9)))
        XCTAssertLessThan(smoothStd, rawStd / 5)
        XCTAssertLessThan(smoothStd, 0.15)
        XCTAssertTrue(settled.allSatisfy(\.isTracking))
    }

    func testFollowsHeadTurnAccurately() {
        let sim = MicSimulator(configuration: config)
        let truth: (Double) -> Double = { t in
            smoothTurn(t, start: 1.0, duration: 0.6, degrees: 30) - smoothTurn(t, start: 2.5, duration: 0.6, degrees: 60)
        }
        let samples = sim.render(duration: 4.5, yawDegrees: truth)
        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        let run = runProcessor(processor, samples: samples)

        func yaw(at time: Double) -> Double { run.poses.min { abs($0.timestamp - time) < abs($1.timestamp - time) }!.yawDegrees }
        XCTAssertEqual(yaw(at: 2.3), 30, accuracy: 1.0, "holds +30° after turning left")
        XCTAssertEqual(yaw(at: 4.3), -30, accuracy: 1.0, "holds −30° after turning right")

        // Lag during motion (after prediction) should stay small.
        var worst = 0.0
        for p in run.poses where p.timestamp > 0.5 {
            let predicted = p.predicted(to: p.timestamp + 0.02) // e.g. 20 ms display latency
            worst = max(worst, abs(predicted.yawDegrees - truth(p.timestamp + 0.02)))
        }
        print(String(format: "turn: worst error with 20 ms prediction %.2f°", worst))
        XCTAssertLessThan(worst, 6)
    }

    func testFastTurnDoesNotCycleSlip() {
        let sim = MicSimulator(configuration: config)
        // 90° in 0.3 s (peak ~470°/s): path moves ~1.5 wavelengths per 100 ms.
        let truth: (Double) -> Double = { t in smoothTurn(t, start: 1.0, duration: 0.3, degrees: 90) }
        let samples = sim.render(duration: 2.5, yawDegrees: truth)
        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        let run = runProcessor(processor, samples: samples)
        XCTAssertEqual(run.poses.last!.yawDegrees, 90, accuracy: 1.5)
    }

    func testRecoversFromDroppedAudioBuffers() {
        let sim = MicSimulator(configuration: config)
        let truth: (Double) -> Double = { t in smoothTurn(t, start: 0.8, duration: 1.0, degrees: 20) }
        let samples = sim.render(duration: 3, yawDegrees: truth)
        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        // Drop ~21 ms of audio mid-turn.
        let run = runProcessor(processor, samples: samples, skip: 60_000..<61_000)
        XCTAssertEqual(run.poses.last!.yawDegrees, 20, accuracy: 1.0)
    }

    func testSurvivesOneToneFadingOutWhileMoving() {
        var sim = MicSimulator(configuration: config)
        sim.toneGain = { tone, t in (tone == 0 && t > 1.0 && t < 1.8) ? 0 : 1 }
        let truth: (Double) -> Double = { t in smoothTurn(t, start: 1.1, duration: 0.5, degrees: 25) }
        let samples = sim.render(duration: 2.6, yawDegrees: truth)
        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        let run = runProcessor(processor, samples: samples)
        XCTAssertEqual(run.poses.last!.yawDegrees, 25, accuracy: 1.0)
        let diag = processor.latestDiagnostics!
        XCTAssertTrue(diag.tones.allSatisfy(\.isValid), "faded tone re-joins")
    }

    func testRecenterAndCalibration() {
        let truth: (Double) -> Double = { t in 10 + smoothTurn(t, start: 1.5, duration: 0.5, degrees: 30) }
        var simConfig = config
        simConfig.calibration.yawDegreesPerMillimeter = 2.0   // the "true" scale in this test
        let sim = MicSimulator(configuration: simConfig)
        let samples = sim.render(duration: 3, yawDegrees: truth)
        var cfg = config
        cfg.calibration.yawDegreesPerMillimeter = 1.0 // wrong on purpose (sim uses 2.0)
        let processor = SonarPoseProcessor(configuration: cfg, sampleRate: sim.sampleRate)
        _ = runProcessor(processor, samples: Array(samples[0..<60_000]))      // to 1.25 s, head at 10°
        processor.recenter()
        let rest = Array(samples[60_000...])
        _ = rest.withUnsafeBufferPointer {
            processor.process($0, firstSampleIndex: 60_000, firstSampleHostTime: 60_000 / sim.sampleRate)
        }
        XCTAssertEqual(processor.latestPose!.yawDegrees, 15, accuracy: 1.0, "uncalibrated: half the true 30°")
        XCTAssertTrue(processor.calibrateYaw(knownDegrees: 30))
        XCTAssertEqual(processor.calibration.yawDegreesPerMillimeter, 2.0, accuracy: 0.1)
    }

    func testClockDriftIsRemovedFromPitch() {
        var cfg = config
        cfg.pitchDriftTimeConstant = 1.5
        let sim = MicSimulator(configuration: cfg)
        // 2 mm/s steady common-mode drift (clock mismatch), head still.
        let samples = sim.render(duration: 10, yawDegrees: { _ in 0 }, commonMM: { t in 2 * t })
        let processor = SonarPoseProcessor(configuration: cfg, sampleRate: sim.sampleRate)
        // Recenter after a few seconds (what an app does after start-up).
        _ = runProcessor(processor, samples: Array(samples[0..<192_000]))
        processor.recenter()
        let rest = Array(samples[192_000...])
        let run = Run(poses: rest.withUnsafeBufferPointer {
            processor.process($0, firstSampleIndex: 192_000, firstSampleHostTime: 4)
        })
        let late = run.poses.map(\.pitchDegrees)
        // Without drift removal pitch would run away at −4°/s (−24° over 6 s).
        print(String(format: "drift: pitch after 6 s %.2f°, worst %.2f°", late.last!, late.map(abs).max()!))
        XCTAssertLessThan(late.map(abs).max()!, 1.5)
        XCTAssertEqual(run.poses.last!.yawDegrees, 0, accuracy: 0.5, "drift cancels in L − R")
    }

    func testLosingSignalMarksNotTracking() {
        var sim = MicSimulator(configuration: config)
        sim.toneGain = { _, t in t > 1.5 ? 0 : 1 }
        let samples = sim.render(duration: 2.2, yawDegrees: { _ in 5 })
        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        let run = runProcessor(processor, samples: samples)
        XCTAssertTrue(run.poses.first { $0.timestamp > 1.2 }!.isTracking)
        XCTAssertFalse(run.poses.last!.isTracking)
    }
}

final class SmoothingImprovementTests: XCTestCase {
    /// Real-world noise far above the assumed floor: the adaptive estimate
    /// should smooth more and stop good readings being thrown out as outliers.
    func testAdaptiveNoiseHandlesUnderestimatedNoise() {
        var base = SonarConfiguration()
        // Scenario is defined in mm at the 0.1.0 scale (20° = 10 mm of path).
        base.calibration.yawDegreesPerMillimeter = 2.0
        base.smoothing.oneEuroEnabled = false      // isolate the Kalman stage
        base.smoothing.measurementNoiseFloorMM = 0.05
        var sim = MicSimulator(configuration: base)
        sim.differentialJitterMetres = 0.0006   // 0.6 mm L/R wobble, good SNR
        let truth: (Double) -> Double = { t in smoothTurn(t, start: 3.0, duration: 0.6, degrees: 20) }
        let samples = sim.render(duration: 5, yawDegrees: truth)

        func measure(adaptive: Bool) -> (std: Double, rejected: Int, final: Double) {
            var cfg = base
            cfg.smoothing.adaptiveMeasurementNoise = adaptive
            let p = SonarPoseProcessor(configuration: cfg, sampleRate: sim.sampleRate)
            let run = runProcessor(p, samples: samples)
            let still = run.poses.filter { $0.timestamp > 1.5 && $0.timestamp < 2.9 }.map(\.yawDegrees)
            let end = run.poses.filter { $0.timestamp > 4.5 }.map(\.yawDegrees)
            return (standardDeviation(still), p.latestDiagnostics!.rejectedMeasurements,
                    end.reduce(0, +) / Double(end.count))
        }
        let fixed = measure(adaptive: false)
        let adaptive = measure(adaptive: true)
        print(String(format: "adaptive noise: std %.3f° → %.3f°, false rejections %d → %d",
                     fixed.std, adaptive.std, fixed.rejected, adaptive.rejected))
        // 0.1.0's two tones: 50 → 5. The 0.2.0 four-tone default: 74 → 21.
        XCTAssertLessThan(adaptive.rejected, fixed.rejected / 3, "far fewer good readings thrown away")
        XCTAssertLessThan(adaptive.std, fixed.std * 0.9)
        XCTAssertEqual(adaptive.final, 20, accuracy: 0.7)
    }

    func testStillnessLockFreezesOutputButFollowsTurns() {
        var cfg = SonarConfiguration()
        cfg.smoothing = .relaxed
        var sim = MicSimulator(configuration: cfg)
        sim.noiseSigma = 0.01
        sim.pathJitterMetres = 0.0003
        let truth: (Double) -> Double = { t in smoothTurn(t, start: 3.0, duration: 1.0, degrees: 25) }
        let samples = sim.render(duration: 6, yawDegrees: truth)
        let p = SonarPoseProcessor(configuration: cfg, sampleRate: sim.sampleRate)
        let run = runProcessor(p, samples: samples)

        let still = run.poses.filter { $0.timestamp > 1.5 && $0.timestamp < 2.9 }
        let distinct = Set(still.map(\.yaw)).count
        print("stillness lock: \(distinct) distinct yaw values over 1.4 s still; final \(run.poses.last!.yawDegrees)°")
        XCTAssertLessThanOrEqual(standardDeviation(still.map(\.yawDegrees)), 0.01)
        XCTAssertTrue(still.allSatisfy { $0.yawVelocity == 0 }, "held output isn't extrapolated")
        XCTAssertEqual(run.poses.last!.yawDegrees, 25, accuracy: 0.8)
        // No jump when releasing: per-hop change stays small.
        let steps = zip(run.poses.dropFirst(), run.poses).map { abs($0.yawDegrees - $1.yawDegrees) }
        XCTAssertLessThan(steps.dropFirst(200).max()!, 0.6)
    }
}

/// Behaviour ported from SonarProbe device testing (0.2.0).
final class DeviceFindingsTests: XCTestCase {
    /// A cough drowns every tone; afterwards tracking must carry on with no offset.
    func testNoiseBurstLeavesNoOffset() {
        let config = SonarConfiguration()
        var sim = MicSimulator(configuration: config)
        sim.noiseBurst = (start: 1.5, end: 2.5, sigma: 0.3)      // ~30 dB above the tones
        let truth: (Double) -> Double = { t in smoothTurn(t, start: 0.6, duration: 0.5, degrees: 15)
                                           + smoothTurn(t, start: 3.0, duration: 0.5, degrees: 10) }
        let samples = sim.render(duration: 4, yawDegrees: truth)
        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        let run = runProcessor(processor, samples: samples)
        let during = run.poses.filter { $0.timestamp > 1.7 && $0.timestamp < 2.4 }
        XCTAssertTrue(during.allSatisfy { abs($0.yawDegrees - 15) < 1.5 }, "holds through the burst")
        XCTAssertEqual(run.poses.last!.yawDegrees, 25, accuracy: 1.0, "no offset after the burst")

        var off = config
        off.noiseBurstThresholdDB = nil
        let p2 = SonarPoseProcessor(configuration: off, sampleRate: sim.sampleRate)
        let r2 = runProcessor(p2, samples: samples)
        print(String(format: "noise burst: final yaw %.1f° with burst pause, %.1f° without (truth 25°)",
                     run.poses.last!.yawDegrees, r2.poses.last!.yawDegrees))
    }

    /// A cough in the middle of a turn: the head moves ~10° while tracking is
    /// held. Afterwards it must not be a wavelength out (found by replaying
    /// a recording with `sonarpose-replay`).
    func testNoiseBurstDuringTurn() {
        let config = SonarConfiguration()
        var sim = MicSimulator(configuration: config)
        sim.noiseBurst = (start: 1.0, end: 1.5, sigma: 0.3)
        // Steady 16°/s turn from 0.5 s to 2.0 s, then hold at 24°.
        let truth: (Double) -> Double = { t in 16 * min(max(t - 0.5, 0), 1.5) }
        let samples = sim.render(duration: 3, yawDegrees: truth)
        let run = runProcessor(SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate), samples: samples)
        XCTAssertEqual(run.poses.last!.yawDegrees, 24, accuracy: 1.5, "no wavelength slip after the burst")
    }

    /// Settings saved by 0.1.0 (no new keys) still load, with new defaults filled in.
    func testDecodesConfigurationSavedByOlderVersion() throws {
        let old = """
        {"leftFrequencies":[19000,20000],"rightFrequencies":[19500,20500],"toneLevelDB":-20,
         "windowDuration":0.01,"hopDuration":0.005,"speedOfSound":343,"minimumSNRDB":10,
         "smoothing":{"kalmanEnabled":true,"kalmanAccelerationNoise":0.5,"outlierGateSigma":4,
           "measurementNoiseFloorMM":0.3,"adaptiveMeasurementNoise":true,"stillnessSpeedDegreesPerSecond":3,
           "oneEuroEnabled":true,"oneEuroMinCutoff":0.8,"oneEuroBeta":0.05,"oneEuroDerivativeCutoff":1},
         "calibration":{"yawDegreesPerMillimeter":1.7,"pitchDegreesPerMillimeter":-2},
         "pitchDriftTimeConstant":30,"maxPredictionInterval":0.05}
        """
        let cfg = try JSONDecoder().decode(SonarConfiguration.self, from: Data(old.utf8))
        XCTAssertEqual(cfg.leftFrequencies, [19_000, 20_000])
        XCTAssertEqual(cfg.calibration.yawDegreesPerMillimeter, 1.7)
        XCTAssertNil(cfg.calibration.yawRightDegreesPerMillimeter)
        XCTAssertEqual(cfg.toneWeighting, .equal)
        XCTAssertEqual(cfg.noiseBurstThresholdDB, 10)
        let round = try JSONDecoder().decode(SonarConfiguration.self, from: JSONEncoder().encode(cfg))
        XCTAssertEqual(round, cfg)
    }

    /// Left and right turns can have different scales.
    func testSeparateRightTurnScale() {
        var config = SonarConfiguration()
        config.calibration = SonarCalibration(yawDegreesPerMillimeter: 0.5, yawRightDegreesPerMillimeter: 0.4)
        var sim = MicSimulator(configuration: config)   // renders with 0.5 °/mm both ways
        sim.seed = 7
        let truth: (Double) -> Double = { t in -smoothTurn(t, start: 0.6, duration: 0.5, degrees: 20) }
        let samples = sim.render(duration: 2, yawDegrees: truth)
        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        let run = runProcessor(processor, samples: samples)
        XCTAssertEqual(run.poses.last!.yawDegrees, -16, accuracy: 0.8, "right turn uses the right scale (0.4/0.5 × 20°)")
    }

    /// Default tones stay within the glasses' flat band and ≥ 200 Hz apart (Hann window).
    func testDefaultTonesFitGlassesAndWindow() {
        let tones = SonarConfiguration().allFrequencies.sorted()
        XCTAssertLessThanOrEqual(tones.last!, 19_500)
        for (a, b) in zip(tones, tones.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 200) }
    }
}
