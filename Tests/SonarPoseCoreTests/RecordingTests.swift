import XCTest
@testable import SonarPoseCore

final class RecordingTests: XCTestCase {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("sonarpose-rec-\(UUID().uuidString)")
    }

    /// Recording then replaying gives exactly what live processing gave,
    /// including a dropped buffer and a recentre.
    func testReplayMatchesLiveProcessing() throws {
        let config = SonarConfiguration()
        var sim = MicSimulator(configuration: config)
        sim.seed = 3
        let samples = sim.render(duration: 2.5, yawDegrees: { t in smoothTurn(t, start: 0.5, duration: 0.6, degrees: 20) })
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let live = SonarPoseProcessor(configuration: config, sampleRate: sim.sampleRate)
        let recorder = try SonarRecorder(directory: dir, configuration: config, sampleRate: sim.sampleRate,
                                         notes: ["test": "replay"])
        let chunk = 256, drop = 62_000..<64_000, recenterAt = 1.6   // dropout while still
        var livePoses: [HeadPose] = []
        var dropped = 0
        var recentred = false
        var i = 0
        while i < samples.count {
            let end = min(i + chunk, samples.count)
            defer { i = end }
            if drop.overlaps(i..<end) { dropped += end - i; continue }           // dropped buffer: never reaches the app
            let slice = Array(samples[i..<end]), host = 100 + Double(i) / sim.sampleRate
            recorder.append(slice, firstSampleIndex: Int64(i), firstSampleHostTime: host)
            for p in live.process(slice, firstSampleIndex: Int64(i), firstSampleHostTime: host) {
                if !recentred && p.timestamp >= 100 + recenterAt {
                    live.recenter(); recorder.mark("recenter", hostTime: p.timestamp); recentred = true
                }
                livePoses.append(p)
                recorder.appendPose(p)
            }
        }
        recorder.appendReference(HeadPose(timestamp: 101, yaw: 0.1, pitch: 0), source: "face")
        try recorder.finish()

        let rec = try SonarRecording(directory: dir)
        XCTAssertEqual(rec.meta.sampleRate, sim.sampleRate)
        XCTAssertEqual(rec.meta.configuration, config)
        XCTAssertEqual(rec.meta.notes["test"], "replay")
        XCTAssertEqual(rec.segments.count, 2, "one segment, then a new one after the dropout")
        XCTAssertEqual(rec.events.map(\.name), ["recenter"])
        XCTAssertEqual(rec.references.first?.source, "face")
        XCTAssertEqual(rec.references.first?.yawDegrees ?? 0, 0.1 * 180 / .pi, accuracy: 0.001)
        XCTAssertEqual(try rec.samples().count, samples.count - dropped, "dropped chunks aren't in the file")

        let replay = try rec.replay(chunk: chunk)
        XCTAssertEqual(replay.poses.count, livePoses.count)
        XCTAssertEqual(replay.diagnostics.count, replay.poses.count)
        let worst = zip(replay.poses, livePoses).map { abs($0.yawDegrees - $1.yawDegrees) }.max() ?? 99
        XCTAssertLessThan(worst, 1e-9, "replay reproduces live output")
        XCTAssertEqual(replay.poses.last!.yawDegrees, 0, accuracy: 0.5, "recentred at the recorded time")

        // A different configuration replays the same audio.
        var other = config
        other.smoothing = .off
        let raw = try rec.replay(configuration: other, chunk: chunk, recenterAtRecordedTimes: false)
        XCTAssertEqual(raw.poses.last!.yawDegrees, 20, accuracy: 1.0)
    }

    func testRefusesToOverwrite() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try SonarRecorder(directory: dir, configuration: SonarConfiguration(), sampleRate: 48_000).finish()
        XCTAssertThrowsError(try SonarRecorder(directory: dir, configuration: SonarConfiguration(), sampleRate: 48_000))
    }

    /// Writes a simulated recording with a perfect reference, for trying
    /// `sonarpose-replay` without a phone: SONARPOSE_SAMPLE_RECORDING=<folder> swift test --filter Sample
    func testWriteSampleRecording() throws {
        guard let path = ProcessInfo.processInfo.environment["SONARPOSE_SAMPLE_RECORDING"] else {
            throw XCTSkip("set SONARPOSE_SAMPLE_RECORDING to write one")
        }
        let config = SonarConfiguration()
        var sim = MicSimulator(configuration: config)
        if ProcessInfo.processInfo.environment["SONARPOSE_SAMPLE_BURST"] != nil { sim.noiseBurst = (start: 4.0, end: 4.5, sigma: 0.3) }
        let truth: (Double) -> Double = { t in 20 * sin(t * 0.8) }
        let samples = sim.render(duration: 8, yawDegrees: truth)
        let rec = try SonarRecorder(directory: URL(fileURLWithPath: path), configuration: config,
                                    sampleRate: sim.sampleRate, notes: ["source": "simulated"])
        var i = 0
        while i < samples.count {
            let end = min(i + 256, samples.count)
            rec.append(Array(samples[i..<end]), firstSampleIndex: Int64(i), firstSampleHostTime: Double(i) / sim.sampleRate)
            i = end
        }
        for k in 0..<(8 * 25) {     // reference at 25 Hz, like AirPods
            let t = Double(k) / 25
            rec.appendReference(HeadPose(timestamp: t, yaw: truth(t) * .pi / 180, pitch: 0), source: "truth")
        }
        try rec.finish()
    }
}
