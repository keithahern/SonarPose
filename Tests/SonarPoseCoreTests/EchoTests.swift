import XCTest
@testable import SonarPoseCore

final class EchoTests: XCTestCase {

    private func rms(_ echoes: [Echo]) -> Double {
        var config = SonarConfiguration()
        config.leftFrequencies = [17000]
        config.rightFrequencies = []
        var sim = MicSimulator(configuration: config)
        sim.noiseSigma = 0
        sim.echoes = echoes
        let x = sim.render(duration: 0.1, yawDegrees: { _ in 0 })
        return (x.map { Double($0) * Double($0) }.reduce(0, +) / Double(x.count)).squareRoot()
    }

    func testEchoHalfAWavelengthLaterCancelsTheTone() {
        let value = rms([Echo(gain: 1, extraMetres: 343.0 / 17000 / 2, yawFollow: 1, commonFollow: 1)])
        XCTAssertEqual(value, 0, accuracy: 1e-6)
    }

    func testEchoOneWavelengthLaterDoublesTheTone() {
        let value = rms([Echo(gain: 1, extraMetres: 343.0 / 17000, yawFollow: 1, commonFollow: 1)])
        XCTAssertEqual(value, 0.0141421, accuracy: 1e-5)
    }

    func testNoEchoesChangesNothing() {
        let plain = MicSimulator(configuration: SonarConfiguration())
        var silent = plain
        silent.echoes = [Echo(gain: 0, extraMetres: 1, yawFollow: 0, commonFollow: 0)]
        let a = plain.render(duration: 0.1, yawDegrees: { 100 * $0 })
        let b = silent.render(duration: 0.1, yawDegrees: { 100 * $0 })
        XCTAssertEqual(a, b)
    }

    func testWeakEchoKeepsTheCentre() {
        let config = SonarConfiguration()
        var sim = MicSimulator(configuration: config)
        sim.echoes = [Echo(gain: 0.4, extraMetres: 0.35, yawFollow: -0.6, commonFollow: 0.5)]
        let samples = sim.render(duration: 5, yawDegrees: { $0 < 1 ? 0 : 30 * sin(.pi / 2 * ($0 - 1)) })
        let run = runProcessor(SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate), samples: samples)
        XCTAssertTrue(run.poses.last!.isTracking)
        XCTAssertEqual(run.poses.last!.yawDegrees, 0, accuracy: 1.5)
    }
}
