import Foundation

/// Generates the left/right tone sets. Real-time safe (no allocation or locks
/// in `render`). `levelDB` / `isMuted` may be changed from another thread.
public final class ToneSynth: @unchecked Sendable {
    public let sampleRate: Double
    private let leftIncrements: [Double]
    private let rightIncrements: [Double]
    private var leftPhases: [Double]
    private var rightPhases: [Double]
    private var gain: Float = 0
    private let smoothing: Float

    /// Total level per side (dBFS), split evenly across that side's tones.
    public var levelDB: Double
    public var isMuted = false

    public init(configuration: SonarConfiguration, sampleRate: Double) {
        self.sampleRate = sampleRate
        let twoPi = 2 * Double.pi
        leftIncrements = configuration.leftFrequencies.map { twoPi * Double($0) / sampleRate }
        rightIncrements = configuration.rightFrequencies.map { twoPi * Double($0) / sampleRate }
        leftPhases = Array(repeating: 0, count: leftIncrements.count)
        rightPhases = Array(repeating: 0, count: rightIncrements.count)
        levelDB = configuration.toneLevelDB
        smoothing = 1 - exp(-1 / Float(sampleRate * 0.03)) // ~30 ms ramps, no clicks
    }

    /// Writes `frames` samples. If `right` is nil (mono output), both tone
    /// sets are summed into `left`. Set `add` to mix into existing content.
    public func render(frames: Int, left: UnsafeMutablePointer<Float>,
                       right: UnsafeMutablePointer<Float>?, add: Bool = false) {
        let twoPi = 2 * Double.pi
        let maxCount = max(leftIncrements.count, rightIncrements.count, 1)
        let perToneLinear = Float(pow(10, levelDB / 20)) / Float(maxCount)
        let target: Float = isMuted ? 0 : perToneLinear

        leftPhases.withUnsafeMutableBufferPointer { lp in
            rightPhases.withUnsafeMutableBufferPointer { rp in
                for i in 0..<frames {
                    gain += (target - gain) * smoothing
                    var l = 0.0, r = 0.0
                    for t in 0..<lp.count {
                        l += sin(lp[t])
                        lp[t] += leftIncrements[t]
                        if lp[t] >= twoPi { lp[t] -= twoPi }
                    }
                    for t in 0..<rp.count {
                        r += sin(rp[t])
                        rp[t] += rightIncrements[t]
                        if rp[t] >= twoPi { rp[t] -= twoPi }
                    }
                    let lf = gain * Float(l), rf = gain * Float(r)
                    if let right {
                        if add { left[i] += lf; right[i] += rf } else { left[i] = lf; right[i] = rf }
                    } else {
                        if add { left[i] += lf + rf } else { left[i] = lf + rf }
                    }
                }
            }
        }
    }
}
