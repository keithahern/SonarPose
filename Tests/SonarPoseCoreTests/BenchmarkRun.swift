import Foundation
import XCTest
@testable import SonarPoseCore

extension BenchmarkCase {
    func simulate(seed: UInt64) -> Run {
        let config = SonarConfiguration()
        var sim = MicSimulator(configuration: config)
        sim.seed = seed

        switch self {
        case .stillNoisy:
            sim.noiseSigma = 0.01
        default:
            break
        }

        switch self {
        case .burstHold, .burstTurn:
            sim.noiseBurst = (start: 1.8, end: 2.3, sigma: 0.3)
        default:
            break
        }

        switch self {
        case .fade:
            sim.toneGain = { tone, t in tone == 0 && t >= 1.5 && t < 2.5 ? 0 : 1 }
        case .loss:
            sim.toneGain = { _, t in t >= 1.8 && t < 2.3 ? 0 : 1 }
        default:
            break
        }

        let duration = self.duration
        let yaw = { t in self.yaw(t) }
        let commonMM = { t in self.commonMM(t) }
        let samples = sim.render(duration: duration, yawDegrees: yaw, commonMM: commonMM)

        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)

        let skip: Range<Int>? = (self == .gap) ? 96_000..<97_920 : nil

        return runProcessor(processor, samples: samples, skip: skip)
    }
}

final class BenchmarkRunTests: XCTestCase {
    func testStillStaysNearZero() {
        let run = BenchmarkCase.stillQuiet.simulate(seed: 11)
        let pose = run.poses.last!
        XCTAssertTrue(pose.isTracking)
        XCTAssertEqual(pose.yawDegrees, 0, accuracy: 1)
    }

    func testSlowTurnArrives() {
        let run = BenchmarkCase.slow.simulate(seed: 11)
        let pose = run.poses.last!
        XCTAssertEqual(pose.yawDegrees, 30, accuracy: 1.5)
    }

    func testGapDropsPoses() {
        let gapRun = BenchmarkCase.gap.simulate(seed: 11)
        let slowRun = BenchmarkCase.slow.simulate(seed: 11)
        XCTAssertLessThan(gapRun.poses.count, slowRun.poses.count)
    }
}
