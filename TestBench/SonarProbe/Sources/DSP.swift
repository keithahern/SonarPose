import Foundation
import os

/// Settings shared between the UI and the two audio threads (render + capture).
///
/// These are read on real-time audio threads without locks. Plain word-sized
/// reads/writes are effectively atomic on arm64, which is good enough for a
/// test rig — a production build should use proper atomics. Tone lists live
/// in fixed storage (no Swift arrays) so the audio threads never touch a
/// reference-counted buffer the main thread might be replacing.
final class SharedParams: @unchecked Sendable {
    static let maxTones = 4

    private let freqs = UnsafeMutablePointer<Double>.allocate(capacity: 2 * SharedParams.maxTones)
    private(set) var countL = 0
    private(set) var countR = 0
    var amplitude: Float = 0.1
    var audibleMix = false
    /// Bumped whenever the tone frequencies change, so the analyzer resets.
    var generation = 0

    init() {
        freqs.initialize(repeating: 0, count: 2 * Self.maxTones)
    }

    deinit { freqs.deallocate() }

    /// Main thread only. Bumps `generation` last so readers see a full set.
    func setTones(left: [Double], right: [Double]) {
        let l = Array(left.prefix(Self.maxTones)), r = Array(right.prefix(Self.maxTones))
        countL = 0
        countR = 0
        for (i, f) in l.enumerated() { freqs[i] = f }
        for (i, f) in r.enumerated() { freqs[Self.maxTones + i] = f }
        countL = l.count
        countR = r.count
        generation += 1
    }

    func freqL(_ i: Int) -> Double { freqs[i] }
    func freqR(_ i: Int) -> Double { freqs[Self.maxTones + i] }
}

/// Generates the left/right inaudible tone sets, plus an optional audible
/// chord standing in for "regular" content like a movie soundtrack.
final class Generator: @unchecked Sendable {
    private let sampleRate: Double
    private var phaseL = [Double](repeating: 0, count: SharedParams.maxTones)
    private var phaseR = [Double](repeating: 0, count: SharedParams.maxTones)
    private var incL = [Double](repeating: 0, count: SharedParams.maxTones)
    private var incR = [Double](repeating: 0, count: SharedParams.maxTones)
    private var chord1 = 0.0, chord2 = 0.0, chord3 = 0.0
    private var gain: Float = 0
    private let smoothing: Float

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        // ~30 ms gain ramp so starting/stopping/level changes don't click.
        smoothing = 1 - exp(-1 / Float(sampleRate * 0.03))
    }

    func render(frames: Int, params: SharedParams,
                left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        let twoPi = 2 * Double.pi
        let nL = params.countL, nR = params.countR
        for i in 0..<nL { incL[i] = twoPi * params.freqL(i) / sampleRate }
        for i in 0..<nR { incR[i] = twoPi * params.freqR(i) / sampleRate }
        // Scale so the summed tones stay near the requested level.
        let perL = 1 / Float(max(1, nL)).squareRoot()
        let perR = 1 / Float(max(1, nR)).squareRoot()
        let inc1 = twoPi * 261.63 / sampleRate
        let inc2 = twoPi * 329.63 / sampleRate
        let inc3 = twoPi * 392.00 / sampleRate
        let target = params.amplitude
        let mix = params.audibleMix

        for i in 0..<frames {
            gain += (target - gain) * smoothing
            var sL = 0.0, sR = 0.0
            for k in 0..<nL {
                sL += sin(phaseL[k])
                phaseL[k] += incL[k]; if phaseL[k] >= twoPi { phaseL[k] -= twoPi }
            }
            for k in 0..<nR {
                sR += sin(phaseR[k])
                phaseR[k] += incR[k]; if phaseR[k] >= twoPi { phaseR[k] -= twoPi }
            }
            var l = gain * perL * Float(sL)
            var r = gain * perR * Float(sR)

            if mix {
                let c = Float(sin(chord1) + sin(chord2) + sin(chord3)) * 0.05
                l += c
                r += c
                chord1 += inc1; if chord1 >= twoPi { chord1 -= twoPi }
                chord2 += inc2; if chord2 >= twoPi { chord2 -= twoPi }
                chord3 += inc3; if chord3 >= twoPi { chord3 -= twoPi }
            }
            left[i] = l
            right[i] = r   // if left == right (mono output) this just overwrites
        }
    }
}

/// Lock-in (I/Q) demodulator for one frequency.
/// Returns amplitude and phase of that frequency over each block.
struct ToneDemod {
    let freq: Double
    private let inc: Double
    private var phase = 0.0
    private var accI = 0.0
    private var accQ = 0.0

    init(freq: Double, sampleRate: Double) {
        self.freq = freq
        inc = 2 * .pi * freq / sampleRate
    }

    mutating func push(_ x: Double) {
        accI += x * cos(phase)
        accQ -= x * sin(phase)
        phase += inc
        if phase >= 2 * .pi { phase -= 2 * .pi }
    }

    mutating func finish(count: Int) -> (amp: Double, phase: Double) {
        let n = Double(count)
        let i = accI / n
        let q = accQ / n
        accI = 0
        accQ = 0
        return (2 * (i * i + q * q).squareRoot(), atan2(q, i))
    }
}

/// Amplitude and phase of one tone over one block.
struct ToneReading: Sendable {
    let freq: Double
    let amp: Double
    let phase: Double
}

/// One 10 ms analysis block.
struct DemodBlock: Sendable {
    let t: Double
    let generation: Int
    let left: [ToneReading]
    let right: [ToneReading]
    let ampNoise: Double
}

/// Runs on the capture thread: demodulates every tone plus a noise reference
/// bin, in 10 ms blocks, and queues the results for the UI to drain.
final class Analyzer: @unchecked Sendable {
    /// Clear of all default tones, and a multiple of 100 Hz, so 10 ms blocks
    /// put it in a spectral null of every tone (all tones are 100 Hz multiples).
    static let noiseHz = 19_800.0

    let sampleRate: Double
    let blockSize: Int
    private var demodL: [ToneDemod] = []
    private var demodR: [ToneDemod] = []
    private var demodN: ToneDemod
    private var generation = -1
    private var inBlock = 0
    private var sampleIndex: Int64 = 0
    /// Largest |sample| seen since the last read (diagnostics; no lock).
    var rawPeak: Float = 0
    private let output = OSAllocatedUnfairLock(initialState: [DemodBlock]())

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        blockSize = max(1, Int((sampleRate / 100).rounded()))
        demodN = ToneDemod(freq: Self.noiseHz, sampleRate: sampleRate)
    }

    func process(_ samples: UnsafePointer<Float>, count: Int, params: SharedParams) {
        let gen = params.generation
        if gen != generation {
            generation = gen
            demodL = (0..<params.countL).map { ToneDemod(freq: params.freqL($0), sampleRate: sampleRate) }
            demodR = (0..<params.countR).map { ToneDemod(freq: params.freqR($0), sampleRate: sampleRate) }
            demodN = ToneDemod(freq: Self.noiseHz, sampleRate: sampleRate)
            inBlock = 0
        }

        for i in 0..<count {
            let x = Double(samples[i])
            if abs(samples[i]) > rawPeak { rawPeak = abs(samples[i]) }
            for k in demodL.indices { demodL[k].push(x) }
            for k in demodR.indices { demodR[k].push(x) }
            demodN.push(x)
            inBlock += 1
            sampleIndex += 1

            if inBlock == blockSize {
                var left: [ToneReading] = []
                var right: [ToneReading] = []
                left.reserveCapacity(demodL.count)
                right.reserveCapacity(demodR.count)
                for k in demodL.indices {
                    let r = demodL[k].finish(count: blockSize)
                    left.append(ToneReading(freq: demodL[k].freq, amp: r.amp, phase: r.phase))
                }
                for k in demodR.indices {
                    let r = demodR[k].finish(count: blockSize)
                    right.append(ToneReading(freq: demodR[k].freq, amp: r.amp, phase: r.phase))
                }
                let n = demodN.finish(count: blockSize)
                let block = DemodBlock(t: Double(sampleIndex) / sampleRate, generation: generation,
                                       left: left, right: right, ampNoise: n.amp)
                output.withLock {
                    if $0.count > 3000 { $0.removeFirst($0.count - 3000) }
                    $0.append(block)
                }
                inBlock = 0
            }
        }
    }

    /// Read from the main thread without a lock (word-sized; test rig).
    var currentTime: Double { Double(sampleIndex) / sampleRate }

    func drain() -> [DemodBlock] {
        output.withLock {
            let out = $0
            $0.removeAll(keepingCapacity: true)
            return out
        }
    }
}

// MARK: - Tracking

/// Tracks the path-length change for one speaker from several tones.
///
/// Every tone's phase is unwrapped continuously into a displacement (mm).
/// The side's estimate is the plain mean of the displacements of tones above
/// the noise (SNR ≥ 10 dB). If every tone is faded the side holds.
///
/// Scored against ARKit face tracking (runs/20261205-000630-table-face2):
/// equal weights without slip snapping gave 4.4° RMS head-yaw error, versus
/// 12° with amplitude² weights + snapping, 16° for that combo as first run on
/// the phone, and 10.6° for the old single-tone method. Snapping hurt because
/// reflections bias each tone by more than half a wavelength at times, so
/// "slip" corrections were usually wrong. Keep `snapEnabled` off unless
/// new evidence says otherwise.
struct SideTracker {
    struct Tone {
        var lastPhase: Double?
        var lastTrackedPhase: Double?   // last phase used for tracking (frozen in bursts)
        var unwrapped = 0.0      // mm, continuous unwrap (never gated)
        var offset = 0.0         // mm, whole-wavelength slip corrections
        var lambda = 0.0         // mm
        var naiveAcc = 0.0       // ungated, uncorrected, since zero (mm)
        var active = false       // passed the SNR gate (with hysteresis)
        var weight = 0.0         // ramps 0...1 towards active
        var value: Double { unwrapped + offset }
    }

    static let speedOfSound = 343.0       // m/s at ~20 °C
    static let minSNRdB = 10.0            // a tone leaves the average below this
    static let joinSNRdB = 13.0           // ...and rejoins only above this
    /// Weight change per 10 ms block (0.05 = a 200 ms fade in or out).
    /// Switching weights instantly made the output jump by several degrees
    /// whenever a tone crossed the gate (461 jumps/min in screen2); ramping
    /// removed them with no loss of accuracy on any face-tracked run.
    static let rampPerBlock = 0.05
    static let snapFraction = 0.6         // of a wavelength, before snapping
    static let snapEnabled = false

    private(set) var tones: [Tone] = []
    private(set) var mm = 0.0
    private(set) var validCount = 0
    private(set) var snaps = 0            // slip corrections made (diagnostics)
    private var zeroRef = 0.0

    mutating func reset(toneCount: Int) {
        tones = Array(repeating: Tone(), count: toneCount)
        mm = 0
        zeroRef = 0
        validCount = 0
    }

    /// Zero the displacement but keep phase references.
    mutating func zero() {
        zeroRef += mm
        mm = 0
        for i in tones.indices { tones[i].naiveAcc = 0 }
    }

    /// `frozen`: a noise burst (e.g. a cough) is drowning the tones. Tracking
    /// pauses and the output holds; afterwards each tone takes the shortest
    /// phase step from its last good phase, which is exact if the head moved
    /// less than half a wavelength per side meanwhile. Without this a cough
    /// left a permanent ~30° offset (screen3); with it, 14.5° -> 5.7° RMS.
    mutating func update(_ readings: [ToneReading], noiseAmp: Double, frozen: Bool = false) {
        if tones.count != readings.count { reset(toneCount: readings.count) }

        var weights = [Double](repeating: 0, count: readings.count)
        for (i, r) in readings.enumerated() {
            tones[i].lambda = Self.speedOfSound / r.freq * 1000
            // Path got longer -> signal arrives later -> phase decreases.
            if let last = tones[i].lastPhase {
                tones[i].naiveAcc += -Self.wrap(r.phase - last) / (2 * .pi) * tones[i].lambda
            }
            tones[i].lastPhase = r.phase
            if !frozen {
                if let last = tones[i].lastTrackedPhase {
                    tones[i].unwrapped += -Self.wrap(r.phase - last) / (2 * .pi) * tones[i].lambda
                }
                tones[i].lastTrackedPhase = r.phase
            }
            let snr = 20 * log10(max(r.amp, 1e-12) / max(noiseAmp, 1e-12))
            if tones[i].active && snr < Self.minSNRdB { tones[i].active = false }
            else if !tones[i].active && snr >= Self.joinSNRdB { tones[i].active = true }
            let target = tones[i].active && !frozen ? 1.0 : 0.0
            tones[i].weight += max(-Self.rampPerBlock, min(Self.rampPerBlock, target - tones[i].weight))
            weights[i] = tones[i].weight
        }

        let good = weights.indices.filter { weights[$0] > 1e-6 }
        validCount = frozen ? 0 : tones.filter(\.active).count
        guard !good.isEmpty, !frozen else { return }   // all faded or burst: hold

        // Snap slipped tones back to the others by whole wavelengths. Tones
        // with no weight are checked too, so they rejoin cleanly.
        if Self.snapEnabled && good.count >= 2 {
            for i in tones.indices {
                let others = good.filter { $0 != i }.map { tones[$0].value }
                guard let ref = Self.median(others) else { continue }
                let diff = tones[i].value - ref
                let lam = tones[i].lambda
                if abs(diff) > Self.snapFraction * lam {
                    tones[i].offset -= (diff / lam).rounded() * lam
                    snaps += 1
                }
            }
        }

        var sum = 0.0, wsum = 0.0
        for i in good { sum += weights[i] * tones[i].value; wsum += weights[i] }
        mm = sum / wsum - zeroRef
    }

    /// Ungated, uncorrected displacement of tone `i` since zero (mm), or nil.
    func naiveMM(_ i: Int) -> Double? { tones.indices.contains(i) ? tones[i].naiveAcc : nil }

    static func wrap(_ d: Double) -> Double {
        var x = d
        while x > .pi { x -= 2 * .pi }
        while x < -.pi { x += 2 * .pi }
        return x
    }

    static func median(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}


/// Detects broadband noise bursts (coughs, claps) from the noise bin: the
/// median over the last 50 ms is 10 dB above the median over the last 2 s.
/// Single-block noise readings swing by ~30 dB, hence the medians.
struct NoiseBurstDetector {
    static let thresholdDB = 10.0
    static let holdBlocks = 10            // stay frozen 100 ms after it ends
    private var short: [Double] = []
    private var long: [Double] = []
    private var hold = 0
    private(set) var isBurst = false

    mutating func update(noiseDB: Double) -> Bool {
        short.append(noiseDB)
        if short.count > 5 { short.removeFirst() }
        var burst = false
        if long.count > 50, let s = SideTracker.median(short), let l = SideTracker.median(long) {
            burst = s > l + Self.thresholdDB
        }
        if !burst {
            long.append(noiseDB)          // keep bursts out of the baseline
            if long.count > 200 { long.removeFirst() }
        }
        if burst { hold = Self.holdBlocks } else if hold > 0 { hold -= 1; burst = true }
        isBurst = burst
        return burst
    }

    mutating func reset() { short.removeAll(); long.removeAll(); hold = 0; isBurst = false }
}
