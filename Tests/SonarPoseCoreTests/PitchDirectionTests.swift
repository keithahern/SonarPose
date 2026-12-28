import XCTest
@testable import SonarPoseCore

final class PitchDirectionTests: XCTestCase {
    /// Looking down brings the glasses' speakers closer to a phone in front.
    func testShorterPathMeansLookingDown() {
        let config = SonarConfiguration()
        let sim = MicSimulator(configuration: config)
        let run = runProcessor(SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate),
                               samples: sim.render(duration: 3, yawDegrees: { _ in 0 }, commonMM: { -smoothTurn($0, start: 1.5, duration: 0.8, degrees: 80) }))
        let pitch = run.poses.last!.pitchDegrees
        XCTAssertLessThan(pitch, -10)
        XCTAssertGreaterThan(pitch, -40)
    }
}
