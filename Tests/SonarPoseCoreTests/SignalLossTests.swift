import XCTest
@testable import SonarPoseCore

final class SignalLossTests: XCTestCase {

    func testAllTonesLostComesBackToCentre() {
        for seed: UInt64 in [10, 18, 23, 137] {
            let poses = BenchmarkCase.loss.simulate(seed: seed).poses
            let last = poses.last!
            XCTAssertEqual(last.yawDegrees, 0, accuracy: 0.5, "seed \(seed)")
            XCTAssertTrue(last.isTracking, "seed \(seed)")
        }
    }

    func testLossDuringTurnKeepsTheAngle() {
        let config = SonarConfiguration()
        var sim = MicSimulator(configuration: config)
        sim.seed = 5
        sim.toneGain = { _, t in t >= 1.8 && t < 1.9 ? 0 : 1 }
        let samples = sim.render(duration: 4, yawDegrees: { smoothTurn($0, start: 1, duration: 2, degrees: 30) })
        let run = runProcessor(SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate), samples: samples)
        let last = run.poses.last!
        XCTAssertEqual(last.yawDegrees, 30, accuracy: 0.5)
    }
}
