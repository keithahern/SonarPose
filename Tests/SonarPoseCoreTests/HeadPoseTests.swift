import XCTest
@testable import SonarPoseCore

final class HeadPoseTests: XCTestCase {
    private let pose = HeadPose(timestamp: 10, yaw: 0.1, pitch: 0.2, roll: 0.3, yawVelocity: 2, pitchVelocity: -1, quality: 0.8, isTracking: false)

    func testPredictsForward() {
        let predicted = pose.predicted(to: 10.02)
        XCTAssertEqual(predicted.yaw, 0.14, accuracy: 1e-9)
        XCTAssertEqual(predicted.pitch, 0.18, accuracy: 1e-9)
        XCTAssertEqual(predicted.timestamp, 10.02, accuracy: 1e-9)
    }

    func testClampsToMaxInterval() {
        let clamped = pose.predicted(to: 11)
        XCTAssertEqual(clamped.yaw, 0.2, accuracy: 1e-9)
        XCTAssertEqual(clamped.pitch, 0.15, accuracy: 1e-9)
        XCTAssertEqual(clamped.timestamp, 10.05, accuracy: 1e-9)

        let custom = pose.predicted(to: 11, maxInterval: 0.1)
        XCTAssertEqual(custom.yaw, 0.3, accuracy: 1e-9)
        XCTAssertEqual(custom.pitch, 0.1, accuracy: 1e-9)
        XCTAssertEqual(custom.timestamp, 10.1, accuracy: 1e-9)
    }

    func testDoesNotPredictBackwards() {
        let predicted = pose.predicted(to: 9)
        XCTAssertEqual(predicted, pose)
    }

    func testKeepsOtherFields() {
        let predicted = pose.predicted(to: 10.02)
        XCTAssertEqual(predicted.roll, pose.roll, accuracy: 1e-9)
        XCTAssertEqual(predicted.yawVelocity, pose.yawVelocity, accuracy: 1e-9)
        XCTAssertEqual(predicted.pitchVelocity, pose.pitchVelocity, accuracy: 1e-9)
        XCTAssertEqual(predicted.quality, pose.quality, accuracy: 1e-9)
        XCTAssertEqual(predicted.isTracking, pose.isTracking)
    }

    func testDegrees() {
        let degreesPose = HeadPose(timestamp: 0, yaw: .pi / 2, pitch: -.pi / 4, roll: .pi)
        XCTAssertEqual(degreesPose.yawDegrees, 90, accuracy: 1e-9)
        XCTAssertEqual(degreesPose.pitchDegrees, -45, accuracy: 1e-9)
        XCTAssertEqual(degreesPose.rollDegrees, 180, accuracy: 1e-9)
    }
}