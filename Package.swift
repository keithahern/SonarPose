// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SonarPose",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        // Full SDK: audio engine + head tracking for iOS. Re-exports the core.
        .library(name: "SonarPose", targets: ["SonarPose"]),
        // Platform-independent signal processing (no AVFoundation), usable on its own.
        .library(name: "SonarPoseCore", targets: ["SonarPoseCore"]),
    ],
    targets: [
        .target(name: "SonarPoseCore"),
        .target(name: "SonarPose", dependencies: ["SonarPoseCore"]),
        // Replays a recording on the Mac and scores it: swift run sonarpose-replay <folder>
        .executableTarget(name: "sonarpose-replay", dependencies: ["SonarPoseCore"]),
        .testTarget(name: "SonarPoseCoreTests", dependencies: ["SonarPoseCore"]),
    ]
)
