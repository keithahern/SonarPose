import XCTest
@testable import SonarPoseCore

final class LongRecordingTests: XCTestCase {
    func testHeaderSizesStopAtTheLimit() {
        let h = WAV.header(sampleRate: 48_000, frames: 1 << 31)
        XCTAssertEqual(h.count, 44)
        XCTAssertEqual(Array(h[4..<8]), [255, 255, 255, 255])
        XCTAssertEqual(Array(h[40..<44]), [255, 255, 255, 255])
    }
}
