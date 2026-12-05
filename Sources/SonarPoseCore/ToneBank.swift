import Foundation

/// Amplitude and phase of one tone over one analysis window.
public struct ToneMeasurement: Sendable, Equatable {
    public var frequency: Int
    /// Linear amplitude (1.0 = full scale sine).
    public var amplitude: Double
    /// Radians, −π…π, relative to an absolute sample-clock reference.
    public var phase: Double
}

/// Measures several tones at once with a Hann-windowed lock-in (single-bin
/// DFT) over sliding windows.
///
/// - The reference phase is derived from the *absolute* sample index with
///   exact integer arithmetic, so it never drifts and gaps in the input can be
///   skipped without losing phase lock.
/// - With a 10 ms Hann window, the spectral nulls fall on every multiple of
///   100 Hz from 200 Hz out, so tones on a 100 Hz grid ≥ 200 Hz apart don't
///   leak into each other, and audible content (kHz away) is suppressed by
///   the window's fast sidelobe roll-off.
public final class ToneBank {
    public let frequencies: [Int]
    public let sampleRate: Int
    public let windowSize: Int
    private let windowSum: Double
    /// Per tone: w[k]·cos(ωk), w[k]·sin(ωk)
    private let tablesCos: [[Double]]
    private let tablesSin: [[Double]]

    public init(frequencies: [Int], sampleRate: Double, windowSize: Int) {
        precondition(windowSize > 1)
        self.frequencies = frequencies
        self.sampleRate = Int(sampleRate.rounded())
        self.windowSize = windowSize
        var window = [Double](repeating: 0, count: windowSize)
        for k in 0..<windowSize {
            // Periodic Hann: exact nulls at multiples of fs/N beyond the main lobe.
            window[k] = 0.5 - 0.5 * cos(2 * .pi * Double(k) / Double(windowSize))
        }
        windowSum = window.reduce(0, +)
        let fs = Double(self.sampleRate)
        tablesCos = frequencies.map { f in
            (0..<windowSize).map { k in window[k] * cos(2 * .pi * Double(f) * Double(k) / fs) }
        }
        tablesSin = frequencies.map { f in
            (0..<windowSize).map { k in window[k] * sin(2 * .pi * Double(f) * Double(k) / fs) }
        }
    }

    /// Analyse `windowSize` samples whose first sample has absolute index `startIndex`.
    /// `samples(k)` returns sample k of the window (0-based).
    public func measure(startIndex: Int64, sample: (Int) -> Float) -> [ToneMeasurement] {
        var results: [ToneMeasurement] = []
        results.reserveCapacity(frequencies.count)
        // Gather once; tone loops are the hot part.
        var x = [Double](repeating: 0, count: windowSize)
        for k in 0..<windowSize { x[k] = Double(sample(k)) }

        let fs = Int64(sampleRate)
        for (t, f) in frequencies.enumerated() {
            let c = tablesCos[t], s = tablesSin[t]
            var re = 0.0, im = 0.0
            for k in 0..<windowSize {
                re += x[k] * c[k]
                im -= x[k] * s[k]
            }
            // Rotate by e^{-iω·startIndex}; ω·n mod 2π computed exactly in integers.
            let cycles = Double((Int64(f) * startIndex) % fs) / Double(fs)
            let theta = -2 * .pi * cycles
            let rr = re * cos(theta) - im * sin(theta)
            let ri = re * sin(theta) + im * cos(theta)
            results.append(ToneMeasurement(
                frequency: f,
                amplitude: 2 * (rr * rr + ri * ri).squareRoot() / windowSum,
                phase: atan2(ri, rr)))
        }
        return results
    }
}
