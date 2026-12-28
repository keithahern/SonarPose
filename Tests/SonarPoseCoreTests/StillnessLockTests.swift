import XCTest
@testable import SonarPoseCore

final class StillnessLockTests: XCTestCase {

    func testHoldsSmallMovement() {
        var lock = StillnessLock(threshold: 0.5, stillSpeed: 1)
        _ = lock.filter(10, speed: 0, dt: 0.01)
        let result = lock.filter(10.4, speed: 0, dt: 0.01)
        XCTAssertEqual(result, 10, accuracy: 1e-9)
        XCTAssertTrue(lock.isHolding)
    }

    func testReleaseDoesNotJump() {
        var lock = StillnessLock(threshold: 0.5, stillSpeed: 1)
        _ = lock.filter(10, speed: 0, dt: 0.01)
        let result = lock.filter(11, speed: 20, dt: 0.01)
        XCTAssertFalse(lock.isHolding)
        XCTAssertGreaterThan(result, 10)
        XCTAssertLessThan(result, 10.2)
        for _ in 0..<200 {
            _ = lock.filter(11, speed: 20, dt: 0.01)
        }
        let last = lock.filter(11, speed: 20, dt: 0.01)
        XCTAssertEqual(last, 11, accuracy: 0.001)
    }

    func testLocksAgainAfterSettling() {
        var lock = StillnessLock(threshold: 0.5, stillSpeed: 1)
        _ = lock.filter(10, speed: 0, dt: 0.01)
        for _ in 0..<200 {
            _ = lock.filter(11, speed: 20, dt: 0.01)
        }
        for _ in 0..<40 {
            _ = lock.filter(11, speed: 0, dt: 0.01)
        }
        XCTAssertTrue(lock.isHolding)
        let result = lock.filter(11.3, speed: 0, dt: 0.01)
        XCTAssertEqual(result, 11, accuracy: 0.001)
    }
}
