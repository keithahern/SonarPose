import Foundation
import XCTest
@testable import SonarPoseCore

enum BenchmarkMetrics {
    static func rms(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let sumOfSquares = xs.reduce(0) { $0 + $1 * $1 }
        return (sumOfSquares / Double(xs.count)).squareRoot()
    }

    static func p95(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let absValues = xs.map { abs($0) }.sorted()
        let n = absValues.count
        let index = max(Int((0.95 * Double(n)).rounded(.up)) - 1, 0)
        return absValues[index]
    }

    static func slopePerMinute(times: [Double], values: [Double]) -> Double {
        guard times.count >= 2, values.count >= 2 else { return 0 }
        let n = Double(times.count)
        let meanT = times.reduce(0, +) / n
        let meanV = values.reduce(0, +) / n
        var numerator = 0.0
        var denominator = 0.0
        for i in 0..<times.count {
            let dt = times[i] - meanT
            let dv = values[i] - meanV
            numerator += dt * dv
            denominator += dt * dt
        }
        guard denominator != 0 else { return 0 }
        return (numerator / denominator) * 60
    }
}

final class BenchmarkMetricsTests: XCTestCase {
    func testRMS() {
        XCTAssertEqual(BenchmarkMetrics.rms([3, 4, 0, 0]), 2.5, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkMetrics.rms([]), 0, accuracy: 1e-9)
    }

    func testNearestRankP95() {
        let reversed = Array((1...100).reversed()).map { Double($0) }
        XCTAssertEqual(BenchmarkMetrics.p95(reversed), 95, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkMetrics.p95([5]), 5, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkMetrics.p95([-7, 1]), 7, accuracy: 1e-9)
    }

    func testSlopePerMinute() {
        let times = [0.0, 1.0, 2.0, 3.0]
        let values = [1.0, 3.0, 5.0, 7.0]
        XCTAssertEqual(BenchmarkMetrics.slopePerMinute(times: times, values: values), 120, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkMetrics.slopePerMinute(times: [1, 1], values: [0, 5]), 0, accuracy: 1e-9)
    }
}
