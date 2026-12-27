import XCTest
@testable import SonarPoseCore

final class ToneSynthTests: XCTestCase {
    private func rms(_ samples: ArraySlice<Float>) -> Double {
        let sum = samples.reduce(Double(0)) { $0 + Double($1) * Double($1) }
        return (sum / Double(samples.count)).squareRoot()
    }

    private func makeSynth() -> ToneSynth {
        let synth = ToneSynth(configuration: SonarConfiguration(), sampleRate: 48_000)
        synth.levelDB = -20
        return synth
    }

    func testStereoLevel() {
        let synth = makeSynth()
        var left = [Float](repeating: 0, count: 48_000)
        var right = [Float](repeating: 0, count: 48_000)
        left.withUnsafeMutableBufferPointer { ptr in
            right.withUnsafeMutableBufferPointer { rptr in
                synth.render(frames: 48_000, left: ptr.baseAddress!, right: rptr.baseAddress!)
            }
        }
        XCTAssertEqual(rms(left[24_000...]), 0.035355, accuracy: 0.0005)
        XCTAssertEqual(rms(right[24_000...]), 0.035355, accuracy: 0.0005)
    }

    func testMonoSumsBothSides() {
        let synth = makeSynth()
        var left = [Float](repeating: 0, count: 48_000)
        left.withUnsafeMutableBufferPointer { ptr in
            synth.render(frames: 48_000, left: ptr.baseAddress!, right: nil)
        }
        XCTAssertEqual(rms(left[24_000...]), 0.05, accuracy: 0.0005)
    }

    func testMuteFadesOut() {
        let synth = makeSynth()
        var left = [Float](repeating: 0, count: 48_000)
        var right = [Float](repeating: 0, count: 48_000)
        left.withUnsafeMutableBufferPointer { lptr in
            right.withUnsafeMutableBufferPointer { rptr in
                synth.render(frames: 48_000, left: lptr.baseAddress!, right: rptr.baseAddress!)
                synth.isMuted = true
                synth.render(frames: 48_000, left: lptr.baseAddress!, right: rptr.baseAddress!)
            }
        }
        let leftPeak = left[47_000...].map { abs($0) }.max() ?? 0
        let rightPeak = right[47_000...].map { abs($0) }.max() ?? 0
        XCTAssertLessThan(leftPeak, 0.0001)
        XCTAssertLessThan(rightPeak, 0.0001)
    }

    func testAddMixesIntoExistingContent() {
        let synth1 = makeSynth()
        var left = [Float](repeating: 0, count: 4_800)
        var right = [Float](repeating: 0, count: 4_800)
        left.withUnsafeMutableBufferPointer { lptr in
            right.withUnsafeMutableBufferPointer { rptr in
                synth1.render(frames: 4_800, left: lptr.baseAddress!, right: rptr.baseAddress!, add: false)
            }
        }

        let synth2 = makeSynth()
        var mixedLeft = [Float](repeating: 0.5, count: 4_800)
        var mixedRight = [Float](repeating: -0.25, count: 4_800)
        mixedLeft.withUnsafeMutableBufferPointer { lptr in
            mixedRight.withUnsafeMutableBufferPointer { rptr in
                synth2.render(frames: 4_800, left: lptr.baseAddress!, right: rptr.baseAddress!, add: true)
            }
        }

        // Compare every sample: the tones cross zero together at some indices.
        let leftError = zip(mixedLeft, left).map { abs($0 - (0.5 + $1)) }.max() ?? 1
        let rightError = zip(mixedRight, right).map { abs($0 - (-0.25 + $1)) }.max() ?? 1
        XCTAssertLessThan(leftError, 0.00001)
        XCTAssertLessThan(rightError, 0.00001)
        XCTAssertGreaterThan(left.map { abs($0) }.max() ?? 0, 0.01)
        XCTAssertGreaterThan(right.map { abs($0) }.max() ?? 0, 0.01)
    }
}
