import XCTest
@testable import SonarPoseCore

final class PredictionJitterTests: XCTestCase {
    private func run(_ yaw: @escaping (Double) -> Double, jitter: Double) -> [HeadPose] {
        let config = SonarConfiguration()
        var sim = MicSimulator(configuration: config)
        sim.differentialJitterMetres = jitter
        return runProcessor(SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate),
                            samples: sim.render(duration: 6, yawDegrees: yaw)).poses.filter { $0.timestamp > 2 }
    }

    /// Looking 30 ms ahead while the head is still must not bring back the jitter the smoothing removed.
    func testLookingAheadStaysSteadyWhileStill() {
        let poses = run({ _ in 0 }, jitter: 0.0005)
        let shown = standardDeviation(poses.map(\.yawDegrees))
        let ahead = standardDeviation(poses.map { $0.predicted(to: $0.timestamp + 0.03).yawDegrees })
        print(String(format: "still: %.3f° shown, %.3f° looking 30 ms ahead", shown, ahead))
        XCTAssertLessThan(ahead, shown + 0.05)
    }

    /// Looking ahead must still cancel most of the lag in a turn.
    func testLookingAheadReducesLagInATurn() {
        let truth: (Double) -> Double = { smoothTurn($0, start: 2.5, duration: 1, degrees: 40) }
        let poses = run(truth, jitter: 0)
        func error(_ ahead: Double) -> Double { poses.map { abs($0.predicted(to: $0.timestamp + ahead).yawDegrees - truth($0.timestamp + ahead)) }.max()! }
        let without = poses.map { abs($0.yawDegrees - truth($0.timestamp + 0.03)) }.max()!
        print(String(format: "turn: worst error %.2f° looking ahead, %.2f° without", error(0.03), without))
        XCTAssertLessThan(error(0.03), without * 0.6)
    }
}
