import Foundation

/// A head orientation sample.
///
/// Angles are radians, right-handed with +Y up and −Z forward (SceneKit /
/// RealityKit convention): positive yaw = turned left, positive pitch = looking up,
/// positive roll = tilted left.
public struct HeadPose: Sendable, Equatable {
    /// Seconds on the host clock (same clock as `CACurrentMediaTime()` and
    /// `ProcessInfo.systemUptime`).
    public var timestamp: Double
    public var yaw: Double
    public var pitch: Double
    public var roll: Double
    /// Yaw rate (rad/s) from the tracker, used for prediction.
    public var yawVelocity: Double
    public var pitchVelocity: Double
    /// 0…1 confidence (signal quality).
    public var quality: Double
    /// False while the tracker has lost its signal; angles are then held.
    public var isTracking: Bool

    public init(timestamp: Double, yaw: Double, pitch: Double, roll: Double = 0,
                yawVelocity: Double = 0, pitchVelocity: Double = 0,
                quality: Double = 1, isTracking: Bool = true) {
        self.timestamp = timestamp
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
        self.yawVelocity = yawVelocity
        self.pitchVelocity = pitchVelocity
        self.quality = quality
        self.isTracking = isTracking
    }

    public var yawDegrees: Double { yaw * 180 / .pi }
    public var pitchDegrees: Double { pitch * 180 / .pi }
    public var rollDegrees: Double { roll * 180 / .pi }

    /// Linear extrapolation to `time`, at most `maxInterval` ahead.
    public func predicted(to time: Double, maxInterval: Double = 0.05) -> HeadPose {
        let dt = min(max(time - timestamp, 0), maxInterval)
        var p = self
        p.yaw += yawVelocity * dt
        p.pitch += pitchVelocity * dt
        p.timestamp = timestamp + dt
        return p
    }
}

/// Anything that produces head poses: the sonar tracker, AirPods, ARKit face
/// tracking, a test replay… Apps code against this so the source can be swapped.
public protocol HeadPoseSource: AnyObject {
    /// Most recent pose (thread-safe). nil before the first sample.
    var latestPose: HeadPose? { get }
    /// Pose extrapolated to `time` (host clock) to hide latency. Use the time
    /// the frame will be on screen, e.g. `CADisplayLink.targetTimestamp`.
    func pose(at time: Double) -> HeadPose?
    /// A new stream of every pose update. Each call gets its own stream.
    func poseUpdates() -> AsyncStream<HeadPose>
    func start() async throws
    func stop()
    /// Make the current direction "straight ahead".
    func recenter()
}

/// Fans one producer out to many AsyncStream consumers. Thread-safe.
public final class PoseBroadcaster<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]

    public init() {}

    public func stream(bufferingNewest limit: Int = 8) -> AsyncStream<Element> {
        AsyncStream(bufferingPolicy: .bufferingNewest(limit)) { continuation in
            let id = UUID()
            lock.lock()
            continuations[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.continuations[id] = nil
                self.lock.unlock()
            }
        }
    }

    public func yield(_ element: Element) {
        lock.lock()
        let targets = Array(continuations.values)
        lock.unlock()
        for c in targets { c.yield(element) }
    }

    public func finish() {
        lock.lock()
        let targets = Array(continuations.values)
        continuations.removeAll()
        lock.unlock()
        for c in targets { c.finish() }
    }
}
