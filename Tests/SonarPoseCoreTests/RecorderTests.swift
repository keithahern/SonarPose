import XCTest
@testable import SonarPoseCore

final class RecorderTests: XCTestCase {

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("sonarpose-rec-\(UUID().uuidString)")
    }

    func testDurationCountsSamples() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = try SonarRecorder(directory: dir, configuration: SonarConfiguration(), sampleRate: 48_000)

        recorder.append([Float](repeating: 0.5, count: 4_800), firstSampleIndex: 0, firstSampleHostTime: 10)
        recorder.append([Float](repeating: 0.5, count: 0), firstSampleIndex: 4_800, firstSampleHostTime: 10.1)

        XCTAssertEqual(recorder.duration, 0.1, accuracy: 1e-12)
    }

    func testGapStartsNewSegment() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = try SonarRecorder(directory: dir, configuration: SonarConfiguration(), sampleRate: 48_000)

        recorder.append([Float](repeating: 0.5, count: 100), firstSampleIndex: 0, firstSampleHostTime: 10)
        recorder.append([Float](repeating: 0.5, count: 100), firstSampleIndex: 100, firstSampleHostTime: 10.5)
        recorder.append([Float](repeating: 0.5, count: 100), firstSampleIndex: 500, firstSampleHostTime: 11)

        try recorder.finish()
        let rec = try SonarRecording(directory: dir)

        XCTAssertEqual(rec.segments, [
            SonarRecording.Segment(fileSample: 0, sampleIndex: 0, hostTime: 10),
            SonarRecording.Segment(fileSample: 200, sampleIndex: 500, hostTime: 11)
        ])
        XCTAssertEqual(try rec.samples().count, 300)
    }

    func testEventNamesKeepCommas() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = try SonarRecorder(directory: dir, configuration: SonarConfiguration(), sampleRate: 48_000)

        recorder.mark("level, low", hostTime: 1.5)
        recorder.mark("two\nlines", hostTime: 2)

        try recorder.finish()
        let rec = try SonarRecording(directory: dir)

        XCTAssertEqual(rec.events, [
            SonarRecording.Event(time: 1.5, name: "level, low"),
            SonarRecording.Event(time: 2, name: "two lines")
        ])
    }

    func testNothingIsAddedAfterFinish() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = try SonarRecorder(directory: dir, configuration: SonarConfiguration(), sampleRate: 48_000)

        recorder.append([Float](repeating: 0.5, count: 100), firstSampleIndex: 0, firstSampleHostTime: 10)
        try recorder.finish()

        recorder.append([Float](repeating: 0.5, count: 100), firstSampleIndex: 100, firstSampleHostTime: 11)
        recorder.mark("late", hostTime: 12)

        try recorder.finish()
        let rec = try SonarRecording(directory: dir)

        XCTAssertEqual(try rec.samples().count, 100)
        XCTAssertEqual(rec.segments.count, 1)
        XCTAssertTrue(rec.events.isEmpty)
    }
}
