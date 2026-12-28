import XCTest
@testable import SonarPoseCore

final class RepeatedDropoutTests: XCTestCase {
    /// Audio is lost mid-turn for 1.5 s, comes back for less than one analysis window, then drops again.
    /// The filters must not coast at turning speed across the whole time.
    func testTwoDropoutsDoNotCoastAcrossBoth() {
        let config = SonarConfiguration()
        let sim = MicSimulator(configuration: config)
        let samples = sim.render(duration: 5, yawDegrees: { smoothTurn($0, start: 1.7, duration: 0.6, degrees: 60) })
        let processor = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        let first = 96_000..<168_192, second = 168_448..<173_312
        var last: HeadPose?
        for i in stride(from: 0, to: samples.count, by: 256) {
            let end = min(i + 256, samples.count)
            if first.overlaps(i..<end) || second.overlaps(i..<end) { continue }
            last = processor.process(Array(samples[i..<end]), firstSampleIndex: Int64(i), firstSampleHostTime: Double(i) / sim.sampleRate).last ?? last
        }
        XCTAssertTrue(last!.isTracking)
        XCTAssertGreaterThan(last!.yawDegrees, 0)
        XCTAssertLessThan(last!.yawDegrees, 61, "coasted past the end of the turn")
    }
}
