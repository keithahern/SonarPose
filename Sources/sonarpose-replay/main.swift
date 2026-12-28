// Replays a SonarPose recording on the Mac and scores it.
//
//   swift run sonarpose-replay <recording-folder> [--smoothing default|responsive|steady|relaxed|off]
//                              [--config file.json] [--csv out.csv]
//
// Scores: jitter (yaw wobble faster than ~2 Hz), and error against the reference poses in the
// recording (face tracking, AirPods…) after removing a constant offset, with drift per minute.
import Foundation
import SonarPoseCore

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let path = args.first, !path.hasPrefix("-") else {
    fail("usage: sonarpose-replay <recording-folder> [--smoothing NAME] [--config file.json] [--csv out.csv]")
}
args.removeFirst()
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

let recording: SonarRecording
do { recording = try SonarRecording(directory: URL(fileURLWithPath: path)) } catch { fail("Can't read \(path): \(error)") }
var config = recording.meta.configuration
if let file = option("--config") {
    do { config = try JSONDecoder().decode(SonarConfiguration.self, from: Data(contentsOf: URL(fileURLWithPath: file))) }
    catch { fail("Can't read \(file): \(error)") }
}
if let name = option("--smoothing") {
    switch name {
    case "default": config.smoothing = SmoothingConfiguration()
    case "responsive": config.smoothing = .responsive
    case "steady": config.smoothing = .steady
    case "relaxed": config.smoothing = .relaxed
    case "off": config.smoothing = .off
    default: fail("Unknown smoothing \(name)")
    }
}

let replay: SonarRecording.Replay
do { replay = try recording.replay(configuration: config) } catch { fail("Replay failed: \(error)") }
let poses = replay.poses
guard poses.count > 10 else { fail("Too little audio to score.") }
let t0 = poses[0].timestamp
let duration = poses.last!.timestamp - t0

// Jitter: yaw minus its own ~0.5 s moving average (removes real head movement), RMS.
func movingAverage(_ x: [Double], _ n: Int) -> [Double] {
    var out = [Double](repeating: 0, count: x.count), sum = 0.0
    var q: [Double] = []
    for (i, v) in x.enumerated() {
        q.append(v); sum += v
        if q.count > n { sum -= q.removeFirst() }
        out[i] = sum / Double(q.count)
    }
    // centre the window
    let shift = n / 2
    return (0..<x.count).map { out[min($0 + shift, x.count - 1)] }
}
func rms(_ x: [Double]) -> Double { x.isEmpty ? 0 : (x.map { $0 * $0 }.reduce(0, +) / Double(x.count)).squareRoot() }
let hop = duration / Double(poses.count)
let yaw = poses.map(\.yawDegrees)
let raw = replay.diagnostics.map(\.rawYawDegrees)
let n = max(3, Int(0.5 / hop))
let jitter = rms(zip(yaw, movingAverage(yaw, n)).map { $0 - $1 })
let rawJitter = rms(zip(raw, movingAverage(raw, n)).map { $0 - $1 })
let tracking = Double(poses.filter(\.isTracking).count) / Double(poses.count)
let bursts = replay.diagnostics.filter(\.isNoiseBurst).count

print("Recording   \(path)")
print(String(format: "Audio       %.1f s, %d segment(s), %d events, %d reference poses",
             duration, recording.segments.count, recording.events.count, recording.references.count))
print(String(format: "Tracking    %.0f%% of the time; noise-burst hold %.1f s", tracking * 100, Double(bursts) * hop))
print(String(format: "Jitter      %.2f° output, %.2f° raw (RMS, faster than ~2 Hz)", jitter, rawJitter))

// Error against each reference source.
var csvRef: [Double?] = Array(repeating: nil, count: poses.count)
for source in Set(recording.references.map(\.source)).sorted() {
    let refs = recording.references.filter { $0.source == source }.sorted { $0.time < $1.time }
    guard refs.count > 10 else { continue }
    var pairs: [(t: Double, est: Double, ref: Double, i: Int)] = []
    var j = 0
    for (i, p) in poses.enumerated() {
        while j + 1 < refs.count && refs[j + 1].time <= p.timestamp { j += 1 }
        guard j + 1 < refs.count, refs[j].time <= p.timestamp else { continue }
        let a = refs[j], b = refs[j + 1]
        guard b.time - a.time < 0.2 else { continue }        // gap in the reference
        let w = (p.timestamp - a.time) / (b.time - a.time)
        pairs.append((p.timestamp, p.yawDegrees, a.yawDegrees + w * (b.yawDegrees - a.yawDegrees), i))
    }
    guard pairs.count > 10 else { continue }
    let offset = pairs.map { $0.ref - $0.est }.sorted()[pairs.count / 2]
    let err = pairs.map { $0.est + offset - $0.ref }
    // Drift: least-squares slope of the error over time.
    let mt = pairs.map(\.t).reduce(0, +) / Double(pairs.count), me = err.reduce(0, +) / Double(err.count)
    // Plain loop: the Linux compiler can't type-check this as one expression.
    var covariance = 0.0, variance = 0.0
    for (pair, e) in zip(pairs, err) {
        covariance += (pair.t - mt) * (e - me)
        variance += (pair.t - mt) * (pair.t - mt)
    }
    let slope = covariance / max(variance, 1e-9)
    let worst = err.map(abs).sorted()[Int(Double(err.count - 1) * 0.95)]
    print("vs " + source.padding(toLength: 8, withPad: " ", startingAt: 0)
          + String(format: " RMS error %.2f°, 95th percentile %.2f°, drift %+.2f°/min (%d matched)",
                   rms(err), worst, slope * 60, pairs.count))
    let sizes = err.map(abs).sorted()
    let within5 = Double(sizes.filter { $0 <= 5 }.count) / Double(sizes.count)
    print(String(format: "Score       within 5° of %@ %.0f%% of the time, typically %.1f° off", source, within5 * 100, sizes[sizes.count / 2]))
    for pair in pairs { csvRef[pair.i] = pair.ref - offset }
}

if let out = option("--csv") {
    var csv = "t_s,yaw_deg,raw_yaw_deg,tracking,noise_burst,reference_yaw_deg\n"
    for (i, p) in poses.enumerated() {
        let d = i < replay.diagnostics.count ? replay.diagnostics[i] : nil
        csv += String(format: "%.4f,%.3f,%.3f,%d,%d,", p.timestamp - t0, p.yawDegrees, d?.rawYawDegrees ?? 0,
                      p.isTracking ? 1 : 0, d?.isNoiseBurst == true ? 1 : 0)
        csv += csvRef[i].map { String(format: "%.3f", $0) } ?? ""
        csv += "\n"
    }
    do { try csv.write(toFile: out, atomically: true, encoding: .utf8) } catch { fail("Can't write \(out): \(error)") }
    print("Wrote \(out)")
}
