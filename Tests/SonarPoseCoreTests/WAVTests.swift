import XCTest
@testable import SonarPoseCore

final class WAVTests: XCTestCase {

    private let samples: [Float] = [0, 0.5, -0.25, 1]

    private func read(_ data: Data) throws -> [Float] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sonarpose-rec-wav-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        return try WAV.readFloat32(url)
    }

    private func body(_ values: [Float]) -> Data {
        values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private func u32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    }

    func testHeaderSizes() throws {
        let h = WAV.header(sampleRate: 48_000, frames: 100)
        XCTAssertEqual(h.count, 44)
        XCTAssertEqual(u32(h, at: 4), 436)
        XCTAssertEqual(u32(h, at: 24), 48_000)
        XCTAssertEqual(u32(h, at: 28), 192_000)
        XCTAssertEqual(u32(h, at: 40), 400)
    }

    func testReadsBackSamples() throws {
        let data = WAV.header(sampleRate: 48_000, frames: 4) + body(samples)
        XCTAssertEqual(try read(data), samples)
    }

    func testSkipsUnknownChunk() throws {
        let h = WAV.header(sampleRate: 48_000, frames: 4)
        var data = Data()
        data.append(h.prefix(36))
        data.append(Data("LIST".utf8))
        data.append(Data([3, 0, 0, 0]))
        data.append(Data([9, 9, 9, 0]))
        data.append(h.suffix(8))
        data.append(body(samples))
        XCTAssertEqual(try read(data), samples)
    }

    func testTruncatedFileKeepsWholeSamples() throws {
        let data = WAV.header(sampleRate: 48_000, frames: 4) + body(samples)
        let truncated = Data(data.dropLast(2))
        XCTAssertEqual(try read(truncated), [0, 0.5, -0.25])
    }

    func testRejectsOtherFiles() throws {
        XCTAssertThrowsError(try read(Data(repeating: 7, count: 100)))
        XCTAssertThrowsError(try read(Data("RIFF".utf8)))
    }
}
