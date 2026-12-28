import XCTest
@testable import SonarPoseCore

final class KalmanFilterTests: XCTestCase {

    func testFirstMeasurementInitialises() {
        var k = ConstantVelocityKalman(accelerationNoise: 3)
        k.predict(dt: 0.1)
        XCTAssertFalse(k.isInitialized)
        let accepted = k.update(measurement: 3, variance: 0.04)
        XCTAssertTrue(accepted)
        XCTAssertTrue(k.isInitialized)
        XCTAssertEqual(k.x, 3, accuracy: 1e-9)
        XCTAssertEqual(k.v, 0, accuracy: 1e-9)
        XCTAssertEqual(k.positionVariance, 0.04, accuracy: 1e-9)
    }

    func testEqualVariancesMeetHalfway() {
        var k = ConstantVelocityKalman(accelerationNoise: 3)
        k.reset(position: 0, variance: 1)
        k.update(measurement: 1, variance: 1)
        XCTAssertEqual(k.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(k.v, 0, accuracy: 1e-9)
        XCTAssertEqual(k.positionVariance, 0.5, accuracy: 1e-9)
        XCTAssertEqual(k.lastInnovation, 1, accuracy: 1e-9)
        XCTAssertEqual(k.lastInnovationVariance, 2, accuracy: 1e-9)
    }

    func testPredictGrowsVariance() {
        var k = ConstantVelocityKalman(accelerationNoise: 3)
        k.reset(position: 0, variance: 1)
        k.predict(dt: 0.1)
        XCTAssertEqual(k.x, 0, accuracy: 1e-9)
        XCTAssertEqual(k.positionVariance, 1.0011, accuracy: 1e-9)
    }

    func testRejectsOutlier() {
        var k = ConstantVelocityKalman(accelerationNoise: 3)
        k.reset(position: 0, variance: 1)
        let rejected = k.update(measurement: 10, variance: 1)
        XCTAssertFalse(rejected)
        XCTAssertEqual(k.x, 0, accuracy: 1e-9)
        XCTAssertEqual(k.consecutiveRejections, 1)
        let accepted = k.update(measurement: 1, variance: 1)
        XCTAssertTrue(accepted)
        XCTAssertEqual(k.consecutiveRejections, 0)
    }

    func testReacquiresAfterMaxRejections() {
        var k = ConstantVelocityKalman(accelerationNoise: 3, maxConsecutiveRejections: 3)
        k.reset(position: 0, variance: 1)
        let r1 = k.update(measurement: 10, variance: 1)
        let r2 = k.update(measurement: 10, variance: 1)
        let r3 = k.update(measurement: 10, variance: 1)
        XCTAssertFalse(r1)
        XCTAssertFalse(r2)
        XCTAssertTrue(r3)
        XCTAssertEqual(k.x, 10, accuracy: 1e-9)
        XCTAssertEqual(k.v, 0, accuracy: 1e-9)
        XCTAssertEqual(k.consecutiveRejections, 0)
    }

    func testReacquiresWithoutVelocityAfterThreeRejections() {
        var k = ConstantVelocityKalman(accelerationNoise: 3)
        k.reset(position: 0, variance: 1)
        let r1 = k.update(measurement: 10, variance: 1)
        let r2 = k.update(measurement: 10, variance: 1)
        let r3 = k.update(measurement: 10, variance: 1)
        XCTAssertFalse(r1)
        XCTAssertFalse(r2)
        XCTAssertFalse(r3)
        let accepted = k.update(measurement: 1, variance: 1)
        XCTAssertTrue(accepted)
        XCTAssertEqual(k.x, 1, accuracy: 1e-9)
        XCTAssertEqual(k.v, 0, accuracy: 1e-9)
        XCTAssertEqual(k.consecutiveRejections, 0)
    }
}
