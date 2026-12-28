import Foundation
import XCTest
@testable import SonarPoseCore

struct BenchmarkRow: Codable, Equatable {
    let scenario: String
    let split: String
    let seed: UInt64
    let rmsDegrees: Double
    let p95Degrees: Double
    let driftDegreesPerMinute: Double
    let untrackedFraction: Double
    let lagMS: Int?

    static func score(_ c: BenchmarkCase, seed: UInt64, split: String) -> BenchmarkRow {
        let run = c.simulate(seed: seed)
        let poses = run.poses.filter { $0.timestamp >= 0.5 }

        let errors = poses.map { $0.yawDegrees - c.yaw($0.timestamp) }
        let times = poses.map { $0.timestamp }

        let rms = BenchmarkMetrics.rms(errors)
        let p95 = BenchmarkMetrics.p95(errors)
        let slope = BenchmarkMetrics.slopePerMinute(times: times, values: errors)

        let untrackedCount = poses.filter { !$0.isTracking }.count
        let untrackedFraction = poses.isEmpty ? 0.0 : Double(untrackedCount) / Double(poses.count)

        let lagMS: Int?
        switch c {
        case .slow, .fast:
            lagMS = BenchmarkLag.milliseconds(times: times, measured: poses.map { $0.yawDegrees }, truth: { c.yaw($0) })
        default:
            lagMS = nil
        }

        return BenchmarkRow(
            scenario: c.rawValue,
            split: split,
            seed: seed,
            rmsDegrees: rms,
            p95Degrees: p95,
            driftDegreesPerMinute: slope,
            untrackedFraction: untrackedFraction,
            lagMS: lagMS
        )
    }
}

final class BenchmarkMatrixTests: XCTestCase {

    func testScoresSlowTurn() {
        let row = BenchmarkRow.score(.slow, seed: 11, split: "development")
        XCTAssertLessThan(row.rmsDegrees, 3.0)
        XCTAssertEqual(row.scenario, "slow")
        XCTAssertNotNil(row.lagMS)
    }

    func testRowRoundTrips() throws {
        let original = BenchmarkRow(
            scenario: "slow",
            split: "development",
            seed: 42,
            rmsDegrees: 1.23,
            p95Degrees: 2.45,
            driftDegreesPerMinute: 0.67,
            untrackedFraction: 0.1,
            lagMS: 5
        )
        let encoder = JSONEncoder()
        let data = try encoder.encode(original)
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(BenchmarkRow.self, from: data)
        XCTAssertEqual(original, decoded)
    }

    func testWriteMatrix() throws {
        guard let outPath = ProcessInfo.processInfo.environment["SONARPOSE_BENCH_OUT"] else {
            throw XCTSkip("set SONARPOSE_BENCH_OUT to write the matrix")
        }

        let devSeeds: [UInt64] = [11, 23, 37]
        let holdoutSeeds: [UInt64] = [101, 137]

        var rows: [BenchmarkRow] = []
        for c in BenchmarkCase.allCases {
            for seed in devSeeds {
                rows.append(BenchmarkRow.score(c, seed: seed, split: "development"))
            }
            for seed in holdoutSeeds {
                rows.append(BenchmarkRow.score(c, seed: seed, split: "holdout"))
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys

        var lines: [String] = []
        for row in rows {
            let data = try encoder.encode(row)
            let line = String(data: data, encoding: .utf8)!
            lines.append(line)
        }

        let content = lines.joined(separator: "\n") + "\n"
        try content.write(toFile: outPath, atomically: true, encoding: .utf8)
    }
}
