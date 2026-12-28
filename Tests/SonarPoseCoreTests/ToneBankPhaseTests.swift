import XCTest
@testable import SonarPoseCore

final class ToneBankPhaseTests: XCTestCase {

    private func tone(_ f: Int, _ amplitude: Double, _ phase: Double, at n: Int64) -> Double {
        let cycles = Double((Int64(f) * n) % 48_000) / 48_000
        return amplitude * cos(2 * .pi * cycles + phase)
    }

    func testPhaseDoesNotDependOnStart() {
        let bank = ToneBank(frequencies: [17_000], sampleRate: 48_000, windowSize: 480)
        for startIndex: Int64 in [0, 123_457, 4_147_200_001] {
            let results = bank.measure(startIndex: startIndex) { k in
                Float(tone(17_000, 0.25, 0.7, at: startIndex + Int64(k)))
            }
            XCTAssertEqual(results.count, 1)
            XCTAssertEqual(results[0].frequency, 17_000)
            XCTAssertEqual(results[0].amplitude, 0.25, accuracy: 1e-5)
            XCTAssertEqual(results[0].phase, 0.7, accuracy: 1e-4)
        }
    }

    func testNeighbouringTonesStaySeparate() {
        let bank = ToneBank(frequencies: [17_000, 17_200], sampleRate: 48_000, windowSize: 480)
        let startIndex: Int64 = 1_000
        let results = bank.measure(startIndex: startIndex) { k in
            let idx = startIndex + Int64(k)
            return Float(tone(17_000, 0.5, 0.3, at: idx) + tone(17_200, 0.01, -1.2, at: idx))
        }
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].amplitude, 0.5, accuracy: 1e-5)
        XCTAssertEqual(results[0].phase, 0.3, accuracy: 1e-3)
        XCTAssertEqual(results[1].amplitude, 0.01, accuracy: 1e-5)
        XCTAssertEqual(results[1].phase, -1.2, accuracy: 1e-3)
    }

    func testSilenceHasNoAmplitude() {
        let bank = ToneBank(frequencies: [17_000, 17_200], sampleRate: 48_000, windowSize: 480)
        let results = bank.measure(startIndex: 0) { _ in Float(0) }
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].amplitude, 0, accuracy: 1e-12)
        XCTAssertEqual(results[1].amplitude, 0, accuracy: 1e-12)
    }
}
