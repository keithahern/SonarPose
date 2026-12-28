import Foundation
import XCTest
@testable import SonarPoseCore

enum BenchmarkCase: String, CaseIterable {
    case stillQuiet, stillNoisy, slow, fast, fade, gap, drift, burstHold, burstTurn, nod, excursion, loss

    var duration: Double {
        self == .drift ? 30 : 6
    }

    func yaw(_ t: Double) -> Double {
        switch self {
        case .slow, .fade, .gap, .burstTurn:
            return smoothTurn(t, start: 1, duration: 2, degrees: 30)
        case .fast:
            return smoothTurn(t, start: 1, duration: 0.3, degrees: 90)
        case .burstHold:
            return smoothTurn(t, start: 0.6, duration: 0.7, degrees: 25)
        case .excursion:
            return smoothTurn(t, start: 1, duration: 0.6, degrees: 60)
                 - smoothTurn(t, start: 3, duration: 0.6, degrees: 60)
        default:
            return 0
        }
    }

    func commonMM(_ t: Double) -> Double {
        switch self {
        case .drift:
            return 2 * t
        case .nod:
            return t >= 1 ? 6 * sin(.pi * (t - 1)) : 0
        default:
            return 0
        }
    }
}

final class BenchmarkCasesTests: XCTestCase {
    func testSlowAndFastTruth() {
        XCTAssertEqual(BenchmarkCase.slow.yaw(2), 15, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkCase.slow.yaw(4), 30, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkCase.fast.yaw(1.15), 45, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkCase.stillQuiet.yaw(3), 0, accuracy: 1e-9)
    }

    func testExcursionReturns() {
        XCTAssertEqual(BenchmarkCase.excursion.yaw(2), 60, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkCase.excursion.yaw(5), 0, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkCase.burstHold.yaw(2), 25, accuracy: 1e-9)
    }

    func testCommonPath() {
        XCTAssertEqual(BenchmarkCase.drift.commonMM(5), 10, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkCase.nod.commonMM(1.5), 6, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkCase.nod.commonMM(0.5), 0, accuracy: 1e-9)
        XCTAssertEqual(BenchmarkCase.slow.commonMM(3), 0, accuracy: 1e-9)
    }
}
