import AVFoundation
import os

/// One timed step of a guided run: at `t` seconds after the script starts,
/// speak `say` and log `event` in the CSV.
struct GuidedStep: Sendable {
    let t: Double
    let event: String
    let say: String
}

enum GuidedScript: String, CaseIterable, Sendable {
    /// Phone fixed on a table in front of you: head turns and nods only.
    case table
    /// Phone in a pocket: adds whole-body turns (torso reference check).
    case pocket
    /// About 20 s of head turns only, for quick checks.
    case quick
    /// Glasses calibration: turn until the object meets the ±20° markers,
    /// then 45 s of free looking to check the world-locked dot.
    case calibrate
    /// Calibrate, then a world-locked virtual screen in the glasses (3DoF test).
    case screen

    var title: String {
        switch self {
        case .table: return "Table (head turns + nods, 95 s)"
        case .pocket: return "Pocket (adds body turns, 125 s)"
        case .quick: return "Quick (2 head turns, 30 s)"
        case .calibrate: return "Calibrate with glasses (75 s)"
        case .screen: return "3DoF screen test (calibrate + 80 s)"
        }
    }

    /// Scripts that start with the glasses calibration.
    var calibrates: Bool { self == .calibrate || self == .screen }

    var steps: [GuidedStep] {
        if self == .screen {
            var s = Array(GuidedScript.calibrate.steps.prefix(5))
            s += [
                GuidedStep(t: 30, event: "cal_cap_centre3", say: "Calibrated. The screen is on. It should stay in place as you look around."),
                GuidedStep(t: 42, event: "screen_left_edge", say: "Look at the left edge of the screen."),
                GuidedStep(t: 49, event: "screen_right_edge", say: "Now the right edge."),
                GuidedStep(t: 56, event: "screen_centre", say: "Back to the middle."),
                GuidedStep(t: 62, event: "away_left", say: "Look well away, to the left."),
                GuidedStep(t: 69, event: "screen_centre", say: "Back to the screen."),
                GuidedStep(t: 75, event: "away_right", say: "Look well away, to the right."),
                GuidedStep(t: 82, event: "screen_centre", say: "Back to the screen."),
                GuidedStep(t: 88, event: "free", say: "Now look around freely, at your own pace."),
                GuidedStep(t: 110, event: "end", say: "Test complete. The screen stays on."),
            ]
            return s
        }
        if self == .calibrate {
            return [
                GuidedStep(t: 0, event: "cal_look", say: "Look at an object straight ahead, through the cross. Keep still."),
                GuidedStep(t: 6, event: "cal_cap_centre", say: "Now turn right, until the object reaches the left marker. Then hold."),
                GuidedStep(t: 13, event: "cal_cap_right", say: "Back to centre."),
                GuidedStep(t: 18, event: "cal_cap_centre2", say: "Now turn left, until the object reaches the right marker. Then hold."),
                GuidedStep(t: 25, event: "cal_cap_left", say: "Back to centre."),
                GuidedStep(t: 30, event: "cal_cap_centre3", say: "Calibrated. Now look around slowly. The red dot should stay on the object."),
                GuidedStep(t: 75, event: "end", say: "Done."),
            ]
        }
        var s: [GuidedStep] = [GuidedStep(t: 0, event: "still", say: "Face forward and keep still.")]
        func turns(from t0: Double, reps: Int) -> Double {
            var t = t0
            for i in 1...reps {
                s.append(GuidedStep(t: t, event: "head_left_\(i)", say: "Turn your head left."))
                s.append(GuidedStep(t: t + 5, event: "head_centre", say: "Back to centre."))
                s.append(GuidedStep(t: t + 10, event: "head_right_\(i)", say: "Turn your head right."))
                s.append(GuidedStep(t: t + 15, event: "head_centre", say: "Back to centre."))
                t += 20
            }
            return t
        }
        switch self {
        case .quick:
            let t = turns(from: 8, reps: 1)
            s.append(GuidedStep(t: t, event: "end", say: "Done."))
        case .calibrate, .screen:
            break
        case .table, .pocket:
            var t = turns(from: 10, reps: 3)            // 10 … 70
            s.append(GuidedStep(t: t, event: "still", say: "Keep still."))
            t += 10                                     // 80
            for i in 1...2 {
                s.append(GuidedStep(t: t, event: "nod_down_\(i)", say: "Look down."))
                s.append(GuidedStep(t: t + 5, event: "head_centre", say: "Back to centre."))
                t += 10
            }                                           // 100
            s.append(GuidedStep(t: t, event: "still", say: "Keep still."))
            t += 10
            if self == .pocket {
                s.append(GuidedStep(t: t, event: "body_left", say: "Turn your whole body left. Keep your head straight."))
                s.append(GuidedStep(t: t + 6, event: "body_centre", say: "Body back to centre."))
                s.append(GuidedStep(t: t + 12, event: "body_right", say: "Turn your whole body right."))
                s.append(GuidedStep(t: t + 18, event: "body_centre", say: "Body back to centre."))
                t += 24
                s.append(GuidedStep(t: t, event: "still", say: "Keep still."))
                t += 6
            }
            s.append(GuidedStep(t: t, event: "end", say: "Test complete."))
        }
        return s
    }
}

/// Settings for a guided run, read from launch arguments so a run can be
/// started from the Mac, e.g.
///   xcrun devicectl device process launch --device <id> com.keithahern.sonarprobe \
///       -guided table -tones multi -levelDB -20 -mic Front -sweep 1
/// (UserDefaults parses `-key value` pairs from the arguments.)
struct GuidedConfig: Sendable {
    var script: GuidedScript = .table
    var tonePreset: TonePreset?
    var tonesL: [Double]?
    var tonesR: [Double]?
    var levelDB: Double?
    var mic: String?
    var sweep = false
    var audible = false
    /// Log ARKit face-tracking head pose as ground truth (phone propped up).
    var face = false
    var label: String?

    /// nil when the app was launched normally (no `-guided`).
    static func fromLaunchArguments() -> GuidedConfig? {
        let d = UserDefaults.standard
        guard let name = d.string(forKey: "guided") else { return nil }
        var c = GuidedConfig()
        c.script = GuidedScript(rawValue: name) ?? .table
        if let p = d.string(forKey: "tones") { c.tonePreset = TonePreset(rawValue: p) }
        // Custom sets: -tonesL 18000,18600,19200 -tonesR 18300,18900,19500
        // (-toneL/-toneR still work for one tone per side.)
        func list(_ key: String) -> [Double]? {
            guard let s = d.string(forKey: key) else { return nil }
            let v = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return v.isEmpty ? nil : v
        }
        c.tonesL = list("tonesL") ?? list("toneL")
        c.tonesR = list("tonesR") ?? list("toneR")
        if d.object(forKey: "levelDB") != nil { c.levelDB = d.double(forKey: "levelDB") }
        c.mic = d.string(forKey: "mic")
        c.sweep = d.bool(forKey: "sweep")
        c.audible = d.bool(forKey: "audible")
        c.face = d.bool(forKey: "face")
        c.label = d.string(forKey: "label")
        return c
    }
}

/// Renders phrases with AVSpeechSynthesizer into buffers at the engine's
/// output format, ahead of time, so cues play exactly on schedule.
@MainActor
final class SpeechRenderer {
    private let synth: AVSpeechSynthesizer = {
        let s = AVSpeechSynthesizer()
        // Rendering to buffers only: keep it away from our audio session.
        s.usesApplicationAudioSession = false
        return s
    }()

    func render(_ text: String, to format: AVAudioFormat) async -> AVAudioPCMBuffer? {
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.voice = AVSpeechSynthesisVoice(language: "en-GB") ?? AVSpeechSynthesisVoice(language: "en-US")

        let chunks: [AVAudioPCMBuffer] = await withCheckedContinuation { cont in
            // Resumes exactly once: on the final (empty) buffer, or after a
            // timeout in case the synthesizer never finishes.
            let state = OSAllocatedUnfairLock(initialState: (done: false, chunks: [AVAudioPCMBuffer]()))
            @Sendable func finish() {
                let result: [AVAudioPCMBuffer]? = state.withLockUnchecked {
                    if $0.done { return nil }
                    $0.done = true
                    return $0.chunks
                }
                if let result { cont.resume(returning: result) }
            }
            // Some iOS versions never send the final empty buffer, so also
            // finish once chunks stop arriving for a moment.
            let lastChunk = OSAllocatedUnfairLock(initialState: Date.distantFuture)
            synth.write(utterance) { buffer in
                if let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 {
                    state.withLockUnchecked { if !$0.done { $0.chunks.append(pcm) } }
                    lastChunk.withLock { $0 = Date() }
                } else {
                    finish()
                }
            }
            @Sendable func poll(_ remaining: Int) {
                let idle = lastChunk.withLock { Date().timeIntervalSince($0) }
                if idle > 0.4 || remaining <= 0 { finish(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { poll(remaining - 1) }
            }
            poll(50) // 5 s cap
        }
        guard let first = chunks.first else { return nil }
        return Self.convert(chunks, from: first.format, to: format)
    }

    private nonisolated static func convert(_ chunks: [AVAudioPCMBuffer], from src: AVAudioFormat,
                                            to dst: AVAudioFormat) -> AVAudioPCMBuffer? {
        // Join the chunks into one source buffer.
        let total = chunks.reduce(0) { $0 + Int($1.frameLength) }
        guard total > 0,
              let joined = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(total))
        else { return nil }
        let bytesPerFrame = Int(src.streamDescription.pointee.mBytesPerFrame)
        let channels = Int(src.isInterleaved ? 1 : src.channelCount)
        for chunk in chunks {
            let srcList = UnsafeMutableAudioBufferListPointer(chunk.mutableAudioBufferList)
            let dstList = UnsafeMutableAudioBufferListPointer(joined.mutableAudioBufferList)
            for ch in 0..<channels {
                guard let s = srcList[ch].mData, let d = dstList[ch].mData else { continue }
                memcpy(d + Int(joined.frameLength) * bytesPerFrame, s, Int(chunk.frameLength) * bytesPerFrame)
            }
            joined.frameLength += chunk.frameLength
        }

        guard let converter = AVAudioConverter(from: src, to: dst) else { return nil }
        let ratio = dst.sampleRate / src.sampleRate
        let capacity = AVAudioFrameCount(Double(total) * ratio) + 4096
        guard let out = AVAudioPCMBuffer(pcmFormat: dst, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return joined
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}
