import XCTest
@testable import SonarPoseCore

final class ToneHandoverTests: XCTestCase {
    /// Strong echoes leave the tones wavelengths apart after a few turns. A tone that then fades out
    /// and back while the head is still must not move the view.
    func testFadingToneDoesNotMoveTheViewAfterTurnsInEchoes() {
        for seed in [11] as [UInt64] {
            let config = SonarConfiguration()
            var sim = MicSimulator(configuration: config)
            sim.seed = seed
            sim.echoes = [Echo(gain: 0.7, extraMetres: 0.35, yawFollow: -0.6, commonFollow: 0.5),
                          Echo(gain: 0.5, extraMetres: 0.8, yawFollow: 0.3, commonFollow: -0.7)]
            sim.toneGain = { k, t in k == Int(t - 17.5) && t >= 17.5 && t.truncatingRemainder(dividingBy: 1) < 0.5 ? 0 : 1 }
            let phase: (Double) -> Double = { .pi / 2 * (min(max($0, 1), 17) - 1) }
            let run = runProcessor(SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate),
                                   samples: sim.render(duration: 26, yawDegrees: { 30 * sin(phase($0)) },
                                                       commonMM: { 7.5 * (1 - cos(phase($0))) }))
            let still = run.poses.filter { $0.timestamp > 18 }.map(\.yawDegrees)
            let steps = zip(still.dropFirst(4), still).map { abs($0 - $1) }
            print(String(format: "handover seed %d: worst 20 ms step %.2f°, range %.1f°", Int(seed), steps.max()!, still.max()! - still.min()!))
            XCTAssertLessThan(steps.max()!, 0.3, "jumped, seed \(seed)")
            XCTAssertLessThan(still.max()! - still.min()!, 2, "wandered, seed \(seed)")
        }
    }
}
