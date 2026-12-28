import XCTest
@testable import SonarPoseCore

final class OneEuroFilterTests: XCTestCase {

    func testFirstValuePassesThrough() {
        var filter = OneEuroFilter(minCutoff: 1, beta: 0, derivativeCutoff: 1)
        XCTAssertEqual(filter.filter(5, dt: 0.01), 5, accuracy: 1e-6)
    }

    func testFixedCutoffStep() {
        var filter = OneEuroFilter(minCutoff: 1, beta: 0, derivativeCutoff: 1)
        _ = filter.filter(0, dt: 0.01)
        XCTAssertEqual(filter.filter(1, dt: 0.01), 0.0591174, accuracy: 1e-6)
    }

    func testBetaFollowsFaster() {
        var filter = OneEuroFilter(minCutoff: 1, beta: 1, derivativeCutoff: 1)
        _ = filter.filter(0, dt: 0.01)
        XCTAssertEqual(filter.filter(1, dt: 0.01), 0.3027850, accuracy: 1e-6)
    }

    func testZeroTimeStep() {
        var filter = OneEuroFilter(minCutoff: 1, beta: 0, derivativeCutoff: 1)
        _ = filter.filter(0, dt: 0.01)
        XCTAssertEqual(filter.filter(7, dt: 0), 7, accuracy: 1e-6)
    }

    func testOffsetAndReset() {
        var filter = OneEuroFilter(minCutoff: 1, beta: 0, derivativeCutoff: 1)
        _ = filter.filter(2, dt: 0.01)
        filter.offset(by: 3)
        XCTAssertEqual(filter.filter(5, dt: 0.01), 5, accuracy: 1e-6)
        filter.reset()
        XCTAssertEqual(filter.filter(-4, dt: 0.01), -4, accuracy: 1e-6)
        filter.reset(to: 1)
        XCTAssertEqual(filter.filter(1, dt: 0.01), 1, accuracy: 1e-6)
    }
}
