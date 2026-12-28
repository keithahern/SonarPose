import Foundation
import XCTest
@testable import SonarPoseCore

enum BenchmarkLag {
    static func milliseconds(times: [Double], measured: [Double], truth: (Double) -> Double) -> Int {
        guard !times.isEmpty else { return 0 }

        var bestLag = 0
        var bestMean = Double.infinity

        for lag in -150...150 {
            let offset = Double(lag) / 1000.0
            var sumOfSquares = 0.0
            for i in 0..<times.count {
                let diff = measured[i] - truth(times[i] - offset)
                sumOfSquares += diff * diff
            }
            let mean = sumOfSquares / Double(times.count)
            if mean < bestMean || (mean == bestMean && abs(lag) < abs(bestLag)) {
                bestMean = mean
                bestLag = lag
            }
        }

        return bestLag
    }
}

final class BenchmarkLagTests: XCTestCase {
    func testFindsLateSignal() {
        let times = (0..<800).map { Double($0) * 0.005 }
        let truth: (Double) -> Double = { smoothTurn($0, start: 1, duration: 2, degrees: 30) }
        let measured = times.map { truth($0 - 0.040) }
        XCTAssertEqual(BenchmarkLag.milliseconds(times: times, measured: measured, truth: truth), 40)
    }

    func testFindsEarlySignal() {
        let times = (0..<800).map { Double($0) * 0.005 }
        let truth: (Double) -> Double = { smoothTurn($0, start: 1, duration: 2, degrees: 30) }
        let measured = times.map { truth($0 + 0.025) }
        XCTAssertEqual(BenchmarkLag.milliseconds(times: times, measured: measured, truth: truth), -25)
    }

    func testZeroLag() {
        let times = (0..<800).map { Double($0) * 0.005 }
        let truth: (Double) -> Double = { smoothTurn($0, start: 1, duration: 2, degrees: 30) }
        let measured = times.map { truth($0) }
        XCTAssertEqual(BenchmarkLag.milliseconds(times: times, measured: measured, truth: truth), 0)
    }
}
