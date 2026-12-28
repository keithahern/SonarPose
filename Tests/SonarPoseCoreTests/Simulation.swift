import Foundation
@testable import SonarPoseCore

/// Deterministic RNG so tests are repeatable.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func gaussian() -> Double {
        let u1 = max(Double(next() >> 11) / Double(1 << 53), 1e-12)
        let u2 = Double(next() >> 11) / Double(1 << 53)
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

/// A reflected copy of every tone. Its path starts `extraMetres` longer than the direct one and follows
/// the head by different amounts, so the two drift in and out of step as the head moves.
struct Echo {
    var gain: Double
    var extraMetres: Double
    var yawFollow: Double
    var commonFollow: Double
}

/// Synthesises what the phone mic hears for a given head motion.
struct MicSimulator {
    var configuration: SonarConfiguration
    var sampleRate = 48_000.0
    /// Linear amplitude of each tone at the mic.
    var toneAmplitude = 0.01
    /// Gaussian noise standard deviation at the mic.
    var noiseSigma = 0.002
    /// Mic sees this extra path jitter (m, std), e.g. tiny body movements, per sample block.
    var pathJitterMetres = 0.0
    /// Jitter that differs between left and right (echoes, cheek/collar movement):
    /// invisible to SNR, shows up directly in yaw.
    var differentialJitterMetres = 0.0
    /// Optional per-tone amplitude override: (toneIndex, time) -> amplitude multiplier.
    var toneGain: ((Int, Double) -> Double)?
    /// Broadband noise burst (e.g. a cough): (start, end) seconds and extra noise std.
    var noiseBurst: (start: Double, end: Double, sigma: Double)?
    /// Reflections of each tone, added to the direct sound.
    var echoes: [Echo] = []
    var seed: UInt64 = 42

    /// yawDegrees(t), pitchMM common path change(t) in mm.
    func render(duration: Double, yawDegrees: (Double) -> Double,
                commonMM: (Double) -> Double = { _ in 0 }) -> [Float] {
        var rng = SplitMix64(state: seed)
        let n = Int(duration * sampleRate)
        let freqs = configuration.allFrequencies
        let leftCount = configuration.leftFrequencies.count
        let c = configuration.speedOfSound
        let gain = configuration.calibration.yawDegreesPerMillimeter
        var out = [Float](repeating: 0, count: n)
        var jitter = 0.0
        var diffJitter = 0.0
        let initialPhases = freqs.indices.map { Double($0) * 1.234 }
        for i in 0..<n {
            let t = Double(i) / sampleRate
            if pathJitterMetres > 0, i % 240 == 0 { jitter = rng.gaussian() * pathJitterMetres }
            if differentialJitterMetres > 0, i % 240 == 0 { diffJitter = rng.gaussian() * differentialJitterMetres }
            let diff = yawDegrees(t) / gain / 1000 + diffJitter   // metres
            let common = commonMM(t) / 1000 + jitter
            let dL = common + diff / 2
            let dR = common - diff / 2
            var x = 0.0
            for (k, f) in freqs.enumerated() {
                let d = k < leftCount ? dL : dR
                let a = toneAmplitude * (toneGain?(k, t) ?? 1)
                x += a * cos(2 * .pi * Double(f) * (t - d / c) + initialPhases[k])
                let half = k < leftCount ? diff / 2 : -diff / 2
                for e in echoes {
                    let path = e.extraMetres + e.commonFollow * common + e.yawFollow * half
                    x += a * e.gain * cos(2 * .pi * Double(f) * (t - path / c) + initialPhases[k])
                }
            }
            x += rng.gaussian() * noiseSigma
            if let b = noiseBurst, t >= b.start, t < b.end { x += rng.gaussian() * b.sigma }
            out[i] = Float(x)
        }
        return out
    }
}

struct Run {
    var poses: [HeadPose] = []
    var rawYaw: [(t: Double, deg: Double)] = []
    var diagnostics: [SonarDiagnostics] = []
}

/// Feeds samples through the processor in audio-callback-sized chunks.
func runProcessor(_ processor: SonarPoseProcessor, samples: [Float], chunk: Int = 256,
                  skip: Range<Int>? = nil) -> Run {
    var run = Run()
    var i = 0
    while i < samples.count {
        let end = min(i + chunk, samples.count)
        if let skip, skip.overlaps(i..<end) { i = end; continue } // simulate dropped buffers
        let slice = Array(samples[i..<end])
        let poses = processor.process(slice, firstSampleIndex: Int64(i),
                                      firstSampleHostTime: Double(i) / processor.sampleRate)
        for p in poses {
            run.poses.append(p)
            if let d = processor.latestDiagnostics { run.rawYaw.append((p.timestamp, d.rawYawDegrees)); run.diagnostics.append(d) }
        }
        i = end
    }
    return run
}

func standardDeviation(_ xs: [Double]) -> Double {
    guard xs.count > 1 else { return 0 }
    let mean = xs.reduce(0, +) / Double(xs.count)
    return (xs.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(xs.count - 1)).squareRoot()
}

/// Smooth 0 → `degrees` turn starting at `start`, taking `duration`.
func smoothTurn(_ t: Double, start: Double, duration: Double, degrees: Double) -> Double {
    let u = min(max((t - start) / duration, 0), 1)
    return degrees * (0.5 - 0.5 * cos(.pi * u))
}
