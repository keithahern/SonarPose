import ARKit
import os
import simd

/// Ground-truth head pose from ARKit face tracking (TrueDepth camera), for
/// scoring the sonar. Needs the phone propped up with the front camera
/// facing the user. Runs headless (no AR view). Doesn't use the microphone.
final class FaceTracker: NSObject, ARSessionDelegate, @unchecked Sendable {
    struct Pose: Sendable {
        var tracked = false
        /// Head turn, degrees; positive = user turned to their left.
        var yaw = 0.0
        /// Head nod, degrees; positive = looking up.
        var pitch = 0.0
        /// Head roll, degrees.
        var roll = 0.0
        /// Head position relative to the camera, mm (z = distance).
        var x = 0.0, y = 0.0, z = 0.0
    }

    static var isSupported: Bool { ARFaceTrackingConfiguration.isSupported }

    private let session = ARSession()
    private let queue = DispatchQueue(label: "face")
    private let latest = OSAllocatedUnfairLock(initialState: Pose())
    private(set) var isRunning = false

    var pose: Pose { latest.withLock { $0 } }

    func start() {
        guard Self.isSupported, !isRunning else { return }
        let config = ARFaceTrackingConfiguration()
        config.providesAudioData = false
        config.isLightEstimationEnabled = false
        session.delegate = self
        session.delegateQueue = queue
        session.run(config, options: [.resetTracking, .removeExistingAnchors])
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        session.pause()
        isRunning = false
        latest.withLock { $0 = Pose() }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard let face = frame.anchors.compactMap({ $0 as? ARFaceAnchor }).first else {
            latest.withLock { $0.tracked = false }
            return
        }
        // Face pose in the camera's frame, so the phone's own orientation
        // doesn't matter. ARKit camera space: +x right, +y up, -z forward
        // (into the scene); the face anchor's +z points out of the face.
        let rel = simd_mul(frame.camera.transform.inverse, face.transform)
        let fwd = simd_make_float3(rel.columns.2)      // out of the face, towards the camera
        let up = simd_make_float3(rel.columns.1)
        let pos = simd_make_float3(rel.columns.3)
        var p = Pose()
        p.tracked = face.isTracked
        // Facing the camera, fwd ≈ (0, 0, 1). Turning left moves fwd towards +x
        // in camera space as seen by the front camera (mirrored); sign is
        // calibrated against the sonar anyway.
        p.yaw = Double(atan2(fwd.x, fwd.z)) * 180 / .pi
        p.pitch = Double(atan2(fwd.y, (fwd.x * fwd.x + fwd.z * fwd.z).squareRoot())) * 180 / .pi
        p.roll = Double(atan2(up.x, up.y)) * 180 / .pi
        p.x = Double(pos.x) * 1000
        p.y = Double(pos.y) * 1000
        p.z = Double(pos.z) * 1000
        latest.withLock { $0 = p }
    }
}
