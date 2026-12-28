import Foundation

/// One-Euro filter (Casiez, Roussel & Vogel, CHI 2012): a low-pass filter
/// whose cutoff rises with speed. Smooth when still, responsive when moving.
public struct OneEuroFilter: Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var derivativeCutoff: Double

    private var lastValue: Double?
    private var lastDerivative = 0.0

    public init(minCutoff: Double, beta: Double, derivativeCutoff: Double) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }

    /// The last output.
    var value: Double? { lastValue }

    public mutating func reset(to value: Double? = nil) {
        lastValue = value
        lastDerivative = 0
    }

    public mutating func filter(_ value: Double, dt: Double) -> Double {
        guard let previous = lastValue, dt > 0 else {
            lastValue = value
            return value
        }
        let rawDerivative = (value - previous) / dt
        let aD = Self.alpha(cutoff: derivativeCutoff, dt: dt)
        lastDerivative += aD * (rawDerivative - lastDerivative)
        let cutoff = minCutoff + beta * abs(lastDerivative)
        let a = Self.alpha(cutoff: cutoff, dt: dt)
        let out = previous + a * (value - previous)
        lastValue = out
        return out
    }

    /// Shift the filter's internal state (e.g. when recentring).
    public mutating func offset(by delta: Double) {
        if let v = lastValue { lastValue = v + delta }
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1 / (2 * .pi * cutoff)
        return 1 / (1 + tau / dt)
    }
}

/// Holds the output perfectly still while the head is still, releasing
/// smoothly once it really moves. Removes residual micro-jitter for content
/// you look at while keeping still (video, reading, lying down).
public struct StillnessLock: Sendable {
    public var threshold: Double
    public var stillSpeed: Double
    /// Time the head must stay slow before the output locks again (s).
    public var settleTime = 0.3
    /// Blend time when releasing, so the output doesn't jump (s).
    public var releaseTime = 0.12

    private var held: Double?
    private var moving = false
    private var offset = 0.0
    private var stillFor = 0.0

    public init(threshold: Double, stillSpeed: Double) {
        self.threshold = threshold
        self.stillSpeed = stillSpeed
    }

    /// True while the output is frozen.
    public var isHolding: Bool { held != nil && !moving }

    public mutating func reset(to value: Double? = nil) {
        held = value
        moving = false
        offset = 0
        stillFor = 0
    }

    public mutating func filter(_ value: Double, speed: Double, dt: Double) -> Double {
        guard let h = held else { held = value; return value }
        if !moving {
            if abs(value - h) <= threshold { return h }
            moving = true
            offset = h - value      // start from the held value, then blend out
            stillFor = 0
        }
        offset *= exp(-dt / releaseTime)
        let out = value + offset
        stillFor = abs(speed) < stillSpeed ? stillFor + dt : 0
        if stillFor >= settleTime {
            moving = false
            held = out
        }
        return out
    }
}

/// 1-D constant-velocity Kalman filter with innovation gating.
/// State: position x, velocity v.
public struct ConstantVelocityKalman: Sendable {
    public private(set) var x = 0.0
    public private(set) var v = 0.0
    // Covariance [[p00, p01], [p01, p11]]
    private var p00 = 1.0, p01 = 0.0, p11 = 1.0
    public private(set) var isInitialized = false
    /// Consecutive measurements rejected by the gate.
    public private(set) var consecutiveRejections = 0
    /// Innovation (measurement − prediction) of the last accepted update.
    public private(set) var lastInnovation = 0.0
    /// Predicted variance of that innovation (P + R).
    public private(set) var lastInnovationVariance = 0.0

    /// Process noise: white acceleration spectral density (units²/s³).
    public var accelerationNoise: Double
    public var gateSigma: Double
    /// After this many consecutive rejections, accept the new level (re-acquire).
    public var maxConsecutiveRejections: Int

    public init(accelerationNoise: Double, gateSigma: Double = 4, maxConsecutiveRejections: Int = 20) {
        self.accelerationNoise = accelerationNoise
        self.gateSigma = gateSigma
        self.maxConsecutiveRejections = maxConsecutiveRejections
    }

    public var positionVariance: Double { p00 }

    public mutating func reset(position: Double, variance: Double) {
        x = position
        v = 0
        p00 = variance
        p01 = 0
        p11 = 1e-2
        isInitialized = true
        consecutiveRejections = 0
    }

    public mutating func shift(by delta: Double) { x += delta }

    public mutating func predict(dt: Double) {
        guard isInitialized, dt > 0 else { return }
        x += v * dt
        let q = accelerationNoise
        let dt2 = dt * dt, dt3 = dt2 * dt
        let n00 = p00 + 2 * dt * p01 + dt2 * p11 + q * dt3 / 3
        let n01 = p01 + dt * p11 + q * dt2 / 2
        let n11 = p11 + q * dt
        p00 = n00; p01 = n01; p11 = n11
    }

    /// Returns false if the measurement was rejected as an outlier.
    @discardableResult
    public mutating func update(measurement z: Double, variance r: Double) -> Bool {
        guard isInitialized else {
            reset(position: z, variance: r)
            return true
        }
        let innovation = z - x
        let s = p00 + r
        if innovation * innovation > gateSigma * gateSigma * s {
            consecutiveRejections += 1
            if consecutiveRejections >= maxConsecutiveRejections {
                // Persistent disagreement: the world changed (or we slipped). Re-acquire.
                reset(position: z, variance: r)
                return true
            }
            return false
        }
        if consecutiveRejections >= 3 {
            // Accepted only because uncertainty grew during a run of rejections:
            // a normal update would inject a large spurious velocity. Re-acquire.
            reset(position: z, variance: r)
            return true
        }
        consecutiveRejections = 0
        lastInnovation = innovation
        lastInnovationVariance = s
        let k0 = p00 / s, k1 = p01 / s
        x += k0 * innovation
        v += k1 * innovation
        let n00 = (1 - k0) * p00
        let n01 = (1 - k0) * p01
        let n11 = p11 - k1 * p01
        p00 = n00; p01 = n01; p11 = n11
        return true
    }
}
