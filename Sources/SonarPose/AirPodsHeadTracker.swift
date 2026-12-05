#if os(iOS)
import CoreMotion
import Foundation
import os
import SonarPoseCore

/// Head tracking from AirPods Pro/Max/3/4 (and recent Beats) — the zero-setup
/// fallback, same API as `SonarHeadTracker`.
/// Requires `NSMotionUsageDescription` in Info.plist.
public final class AirPodsHeadTracker: HeadPoseSource, @unchecked Sendable {
    public enum TrackerError: LocalizedError {
        case unavailable
        case denied

        public var errorDescription: String? {
            switch self {
            case .unavailable: return "Headphone motion isn't available (no supported AirPods connected?)."
            case .denied: return "Motion access was denied."
            }
        }
    }

    /// Flip axes if your setup reports them reversed.
    public var invertYaw = false
    public var invertPitch = false
    public var maxPredictionInterval = 0.05

    private let manager = CMHeadphoneMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        q.name = "SonarPose.airpods"
        return q
    }()
    private let broadcaster = PoseBroadcaster<HeadPose>()
    private let latest = OSAllocatedUnfairLock<HeadPose?>(initialState: nil)

    // motionQueue-only state
    private var reference: CMAttitude?
    private var wantsRecenter = true
    private var last: (time: Double, yaw: Double, pitch: Double)?
    private var yawVelocity = 0.0
    private var pitchVelocity = 0.0

    public init() {}

    public var isAvailable: Bool { manager.isDeviceMotionAvailable }

    public var latestPose: HeadPose? { latest.withLock { $0 } }

    public func pose(at time: Double) -> HeadPose? {
        latestPose?.predicted(to: time, maxInterval: maxPredictionInterval)
    }

    public func poseUpdates() -> AsyncStream<HeadPose> { broadcaster.stream() }

    public func start() async throws {
        if CMHeadphoneMotionManager.authorizationStatus() == .denied { throw TrackerError.denied }
        guard manager.isDeviceMotionAvailable else { throw TrackerError.unavailable }
        manager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            self.handle(motion)
        }
    }

    public func stop() {
        manager.stopDeviceMotionUpdates()
    }

    public func recenter() {
        motionQueue.addOperation { [weak self] in self?.wantsRecenter = true }
    }

    private func handle(_ motion: CMDeviceMotion) {
        let attitude = motion.attitude
        if wantsRecenter || reference == nil {
            reference = attitude.copy() as? CMAttitude
            wantsRecenter = false
            last = nil
        }
        if let reference { attitude.multiply(byInverseOf: reference) }

        let yaw = invertYaw ? -attitude.yaw : attitude.yaw
        let pitch = invertPitch ? -attitude.pitch : attitude.pitch
        let t = motion.timestamp
        if let last, t > last.time {
            let dt = t - last.time
            let a = min(1, dt / 0.03)
            yawVelocity += (wrap(yaw - last.yaw) / dt - yawVelocity) * a
            pitchVelocity += ((pitch - last.pitch) / dt - pitchVelocity) * a
        }
        last = (t, yaw, pitch)

        let pose = HeadPose(timestamp: t, yaw: yaw, pitch: pitch, roll: attitude.roll,
                            yawVelocity: yawVelocity, pitchVelocity: pitchVelocity,
                            quality: 1, isTracking: true)
        latest.withLock { $0 = pose }
        broadcaster.yield(pose)
    }

    private func wrap(_ angle: Double) -> Double {
        var a = angle
        while a > .pi { a -= 2 * .pi }
        while a < -.pi { a += 2 * .pi }
        return a
    }
}
#endif
