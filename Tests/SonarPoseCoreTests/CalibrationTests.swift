import XCTest
@testable import SonarPoseCore

final class CalibrationTests: XCTestCase {
    func testSameScaleBothWays() {
        let calibration = SonarCalibration()
        XCTAssertEqual(calibration.yawScale(forDifferenceMM: -1), 0.5)
        XCTAssertEqual(calibration.yawScale(forDifferenceMM: 1), 0.5)
    }

    func testSeparateRightScale() {
        let calibration = SonarCalibration(yawDegreesPerMillimeter: 0.5, yawRightDegreesPerMillimeter: 0.7)
        XCTAssertEqual(calibration.yawScale(forDifferenceMM: -1), 0.7)
        XCTAssertEqual(calibration.yawScale(forDifferenceMM: 1), 0.5)
        XCTAssertEqual(calibration.yawScale(forDifferenceMM: 0), 0.5)
    }
}
