import XCTest
@testable import SonarPoseCore

final class DropoutTests: XCTestCase {

    /// Last pose after a turn from 0 to `degrees` with `ms` of audio missing in the middle.
    private func lastPose(droppedMS ms: Int, start: Double, duration: Double, degrees: Double) -> HeadPose {
        let config = SonarConfiguration()
        let sim = MicSimulator(configuration: config)
        let samples = sim.render(duration: 3.6, yawDegrees: { smoothTurn($0, start: start, duration: duration, degrees: degrees) })
        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        return runProcessor(processor, samples: samples, skip: 94_000..<(94_000 + ms * 48)).poses.last!
    }

    func testFastTurnSurvivesDropouts() {
        for ms in [30, 43, 100, 200] {
            let pose = lastPose(droppedMS: ms, start: 1.7, duration: 0.6, degrees: 60)
            XCTAssertEqual(pose.yawDegrees, 60, accuracy: 0.5, "\(ms) ms")
        }
    }

    func testSlowTurnSurvivesDropouts() {
        for ms in [43, 100, 200] {
            let pose = lastPose(droppedMS: ms, start: 1, duration: 2, degrees: 30)
            XCTAssertEqual(pose.yawDegrees, 30, accuracy: 0.5, "\(ms) ms")
        }
    }

    func testLongDropoutStillTracks() {
        let pose = lastPose(droppedMS: 300, start: 1, duration: 2, degrees: 0)
        XCTAssertTrue(pose.isTracking)
        XCTAssertEqual(pose.yawDegrees, 0, accuracy: 0.5)
    }
}
