#if canImport(simd)
import simd

public extension HeadPose {
    /// Orientation as a quaternion: yaw about +Y, then pitch about +X, then
    /// roll about +Z. Assign to a camera node's `simdOrientation` (SceneKit)
    /// or an entity's `orientation` (RealityKit) for a world-locked scene.
    var simdQuaternion: simd_quatf {
        let qYaw = simd_quatf(angle: Float(yaw), axis: SIMD3<Float>(0, 1, 0))
        let qPitch = simd_quatf(angle: Float(pitch), axis: SIMD3<Float>(1, 0, 0))
        let qRoll = simd_quatf(angle: Float(roll), axis: SIMD3<Float>(0, 0, 1))
        return qYaw * qPitch * qRoll
    }
}
#endif
