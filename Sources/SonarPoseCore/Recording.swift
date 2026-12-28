import Foundation

// A recording is a folder:
//
//   meta.json       configuration, sample rate, SDK version, notes
//   audio.wav       raw mic samples, mono 32-bit float
//   segments.csv    file_sample,sample_index,host_time  (one row per continuous stretch;
//                   a new row after every dropped buffer or restart)
//   events.csv      host_time,event                      (recenter, tone level, app marks…)
//   reference.csv   host_time,yaw_deg,pitch_deg,roll_deg,source   (face tracking, AirPods…)
//   poses.csv       host_time,yaw_deg,pitch_deg,tracking (what the app saw live)
//
// Plain files, so recordings can be read from Python as well as replayed here.

/// Writes a recording. Not real-time safe (it does file I/O): call it from a
/// processing queue, not the audio callback. Thread-safe.
public final class SonarRecorder: @unchecked Sendable {
    public static let formatVersion = 1

    public let directory: URL
    private let lock = NSLock()
    private let audio: FileHandle
    private var audioBuffer = Data()
    private var samplesWritten: Int64 = 0
    private var nextIndex: Int64?
    private var text: [String: String] = ["segments.csv": "file_sample,sample_index,host_time\n",
                                          "events.csv": "host_time,event\n",
                                          "reference.csv": "host_time,yaw_deg,pitch_deg,roll_deg,source\n",
                                          "poses.csv": "host_time,yaw_deg,pitch_deg,tracking\n"]
    private var finished = false
    private let sampleRate: Double

    /// Creates the folder (it must not already contain a recording).
    public init(directory: URL, configuration: SonarConfiguration, sampleRate: Double,
                notes: [String: String] = [:]) throws {
        self.directory = directory
        self.sampleRate = sampleRate
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let wav = directory.appendingPathComponent("audio.wav")
        guard !fm.fileExists(atPath: wav.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: wav.path])
        }
        let meta = SonarRecording.Meta(formatVersion: Self.formatVersion, sampleRate: sampleRate,
                                       configuration: configuration, created: Date(), notes: notes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(meta).write(to: directory.appendingPathComponent("meta.json"))
        fm.createFile(atPath: wav.path, contents: WAV.header(sampleRate: sampleRate, frames: 0))
        audio = try FileHandle(forWritingTo: wav)
        audio.seekToEndOfFile()
    }

    deinit { try? finish() }

    /// Raw mic samples, exactly as passed to `SonarPoseProcessor.process`.
    public func append(_ samples: [Float], firstSampleIndex: Int64, firstSampleHostTime: Double) {
        samples.withUnsafeBufferPointer {
            append($0, firstSampleIndex: firstSampleIndex, firstSampleHostTime: firstSampleHostTime)
        }
    }

    public func append(_ samples: UnsafeBufferPointer<Float>, firstSampleIndex: Int64, firstSampleHostTime: Double) {
        guard !samples.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        if nextIndex != firstSampleIndex {
            text["segments.csv"]! += "\(samplesWritten),\(firstSampleIndex),\(Self.f(firstSampleHostTime, 6))\n"
        }
        nextIndex = firstSampleIndex + Int64(samples.count)
        audioBuffer.append(Data(buffer: samples))
        samplesWritten += Int64(samples.count)
        if audioBuffer.count >= 64 * 1024 { flushAudio() }
    }

    /// Something that happened (recenter, a tone level change, an app's own marker).
    public func mark(_ event: String, hostTime: Double) {
        let clean = event.replacingOccurrences(of: "\n", with: " ")
        add("events.csv", "\(Self.f(hostTime, 6)),\(clean)\n")
    }

    /// A pose from an independent source to judge sonar against (face tracking, AirPods…).
    public func appendReference(_ pose: HeadPose, source: String) {
        add("reference.csv", "\(Self.f(pose.timestamp, 6)),\(Self.f(pose.yawDegrees, 3)),"
            + "\(Self.f(pose.pitchDegrees, 3)),\(Self.f(pose.roll * 180 / .pi, 3)),\(source)\n")
    }

    /// A pose the tracker produced live.
    public func appendPose(_ pose: HeadPose) {
        add("poses.csv", "\(Self.f(pose.timestamp, 6)),\(Self.f(pose.yawDegrees, 3)),"
            + "\(Self.f(pose.pitchDegrees, 3)),\(pose.isTracking ? 1 : 0)\n")
    }

    /// Seconds of audio written so far.
    public var duration: Double {
        lock.lock(); defer { lock.unlock() }
        return Double(samplesWritten) / sampleRate
    }

    /// Writes everything out and closes the files. Called automatically on deinit.
    public func finish() throws {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        flushAudio()
        audio.seek(toFileOffset: 0)
        audio.write(WAV.header(sampleRate: sampleRate, frames: samplesWritten))
        audio.closeFile()
        for (name, body) in text {
            try body.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    private func add(_ file: String, _ line: String) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        text[file]! += line
    }

    private func flushAudio() {
        guard !audioBuffer.isEmpty else { return }
        audio.write(audioBuffer)
        audioBuffer.removeAll(keepingCapacity: true)
    }

    static func f(_ x: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", x) }
}

/// A recording made by `SonarRecorder`, for replaying through the processor.
public struct SonarRecording: Sendable {
    public struct Meta: Codable, Sendable {
        public var formatVersion: Int
        public var sampleRate: Double
        public var configuration: SonarConfiguration
        public var created: Date
        public var notes: [String: String]
    }

    public struct Segment: Sendable, Equatable {
        public var fileSample: Int64
        public var sampleIndex: Int64
        public var hostTime: Double
    }

    public struct Reference: Sendable, Equatable {
        public var time: Double
        public var yawDegrees: Double
        public var pitchDegrees: Double
        public var rollDegrees: Double
        public var source: String
    }

    public struct Event: Sendable, Equatable {
        public var time: Double
        public var name: String
    }

    /// Output of a replay: every pose, with the diagnostics at that moment.
    public struct Replay: Sendable {
        public var poses: [HeadPose] = []
        public var diagnostics: [SonarDiagnostics] = []
    }

    public let directory: URL
    public let meta: Meta
    public let segments: [Segment]
    public let events: [Event]
    public let references: [Reference]

    public init(directory: URL) throws {
        self.directory = directory
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        meta = try decoder.decode(Meta.self, from: Data(contentsOf: directory.appendingPathComponent("meta.json")))
        segments = Self.rows(directory, "segments.csv").compactMap { c in
            guard c.count >= 3, let f = Int64(c[0]), let i = Int64(c[1]), let t = Double(c[2]) else { return nil }
            return Segment(fileSample: f, sampleIndex: i, hostTime: t)
        }
        events = Self.rows(directory, "events.csv").compactMap { c in
            guard c.count >= 2, let t = Double(c[0]) else { return nil }
            return Event(time: t, name: c[1...].joined(separator: ","))
        }
        references = Self.rows(directory, "reference.csv").compactMap { c in
            guard c.count >= 5, let t = Double(c[0]), let y = Double(c[1]), let p = Double(c[2]),
                  let r = Double(c[3]) else { return nil }
            return Reference(time: t, yawDegrees: y, pitchDegrees: p, rollDegrees: r, source: c[4])
        }
    }

    /// The raw mic samples.
    public func samples() throws -> [Float] {
        try WAV.readFloat32(directory.appendingPathComponent("audio.wav"))
    }

    /// Runs the audio back through a fresh processor, in the same chunks as a
    /// live audio callback (`chunk` samples), with the same sample indices and
    /// host times as when recorded, so dropouts replay as dropouts. Recentres
    /// happen at the recorded times. `configuration` defaults to the recorded one.
    public func replay(configuration: SonarConfiguration? = nil, chunk: Int = 256,
                       recenterAtRecordedTimes: Bool = true) throws -> Replay {
        let audio = try samples()
        let processor = SonarPoseProcessor(configuration: configuration ?? meta.configuration,
                                           sampleRate: meta.sampleRate)
        var recenters = recenterAtRecordedTimes ? events.filter { $0.name == "recenter" }.map(\.time) : []
        var out = Replay()
        let segs = segments.isEmpty ? [Segment(fileSample: 0, sampleIndex: 0, hostTime: 0)] : segments
        for (n, seg) in segs.enumerated() {
            let end = n + 1 < segs.count ? Int(segs[n + 1].fileSample) : audio.count
            var i = Int(seg.fileSample)
            while i < end {
                let j = min(i + chunk, end)
                let offset = Int64(i) - seg.fileSample
                let poses = processor.process(Array(audio[i..<j]), firstSampleIndex: seg.sampleIndex + offset,
                                              firstSampleHostTime: seg.hostTime + Double(offset) / meta.sampleRate)
                for pose in poses {
                    while let r = recenters.first, r <= pose.timestamp {
                        processor.recenter()
                        recenters.removeFirst()
                    }
                    out.poses.append(pose)
                    if let d = processor.latestDiagnostics { out.diagnostics.append(d) }
                }
                i = j
            }
        }
        return out
    }

    private static func rows(_ dir: URL, _ name: String) -> [[String]] {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").dropFirst().map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
    }
}

/// Minimal mono 32-bit float WAV (format 3).
enum WAV {
    static func header(sampleRate: Double, frames: Int64) -> Data {
        let dataBytes = UInt32(clamping: frames * 4)
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(clamping: 36 + frames * 4))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(3); u16(1)                                   // IEEE float, mono
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate) * 4)
        u16(4); u16(32)
        d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        return d
    }

    static func readFloat32(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        guard data.count >= 44, data.prefix(4) == Data("RIFF".utf8) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
        }
        // Walk the chunks to find "data" (tolerates extra chunks from other tools).
        var p = 12
        while p + 8 <= data.count {
            let id = String(decoding: data[p..<p + 4], as: UTF8.self)
            let size = Int(data[p + 4..<p + 8].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
            if id == "data" {
                let end = min(p + 8 + size, data.count)
                let count = (end - p - 8) / 4
                return data[(p + 8)..<(p + 8 + count * 4)].withUnsafeBytes { raw in
                    (0..<count).map { Float(bitPattern: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self).littleEndian) }
                }
            }
            p += 8 + size + (size & 1)
        }
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
    }
}
