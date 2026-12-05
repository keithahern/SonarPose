import AVFoundation

enum ProbeError: LocalizedError {
    case noInput

    var errorDescription: String? {
        switch self {
        case .noInput: return "No microphone input available."
        }
    }
}

/// Which tones each glasses speaker plays. All are multiples of 100 Hz so
/// 10 ms analysis blocks keep them (and the 19.8 kHz noise bin) orthogonal.
enum TonePreset: String, CaseIterable, Sendable {
    /// Four tones per speaker spread over the glasses' flat band (17–19.5 kHz).
    /// Wider spacing makes fades less correlated: in the first comparison
    /// (cal4 vs cal5, 2026-12-05) error vs ARKit dropped from 2.9° to 1.3°.
    case wide
    /// Three tones per speaker, 18.0–19.5 kHz (the earlier default).
    case multi
    /// The original single tone per speaker.
    case single

    var left: [Double] {
        switch self {
        case .wide: return [17_000, 17_800, 18_600, 19_400]
        case .multi: return [18_000, 18_600, 19_200]
        case .single: return [19_000]
        }
    }
    var right: [Double] {
        switch self {
        case .wide: return [17_400, 18_200, 19_000, 19_500]
        case .multi: return [18_300, 18_900, 19_500]
        case .single: return [19_500]
        }
    }
    var title: String {
        switch self {
        case .wide: return "4 per speaker (17.0–19.5 kHz)"
        case .multi: return "3 per speaker (18.0–19.5 kHz)"
        case .single: return "1 per speaker (19.0 / 19.5 kHz)"
        }
    }
}

/// Audio-session / graph choices, varied by the diagnostic mode.
struct EngineSetup: Sendable, CustomStringConvertible {
    var mode: AVAudioSession.Mode = .measurement
    var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker]
    var speech = true
    var preferBuiltInMic = true
    /// Capture with an input tap instead of an AVAudioSinkNode.
    var useTap = false

    var description: String {
        "mode=\(mode.rawValue) opts=\(options.rawValue) speech=\(speech) builtInPref=\(preferBuiltInMic) tap=\(useTap)"
    }
}

/// Owns the AVAudioEngine: plays the tones out (to the glasses, when
/// connected) and feeds the built-in mic into the Analyzer.
final class ProbeEngine: @unchecked Sendable {

    let params = SharedParams()
    private var engine: AVAudioEngine?
    private var analyzer: Analyzer?
    private var speechPlayer: AVAudioPlayerNode?
    /// Mono float format at the output rate; speech buffers must match it.
    private(set) var speechFormat: AVAudioFormat?
    private(set) var outputRate = 0.0
    private(set) var inputRate = 0.0
    var setup = EngineSetup()

    var isRunning: Bool { engine?.isRunning ?? false }

    func start() throws {
        stop()

        let session = AVAudioSession.sharedInstance()
        // .measurement turns off AGC / noise suppression / voice EQ on the mic.
        try session.setCategory(.playAndRecord, mode: setup.mode, options: setup.options)
        try? session.setPreferredSampleRate(48_000)
        try? session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
        // Listen with the phone's own mic even if the glasses expose one.
        if setup.preferBuiltInMic,
           let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? session.setPreferredInput(mic)
        } else if !setup.preferBuiltInMic {
            try? session.setPreferredInput(nil)
        }

        let engine = AVAudioEngine()

        // Output: stereo tone generator -> main mixer -> hardware (the glasses).
        let hwOut = engine.outputNode.inputFormat(forBus: 0)
        let outRate = hwOut.sampleRate > 0 ? hwOut.sampleRate : session.sampleRate
        guard let srcFormat = AVAudioFormat(standardFormatWithSampleRate: outRate, channels: 2) else {
            throw ProbeError.noInput
        }
        let source = Self.makeSource(format: srcFormat,
                                     generator: Generator(sampleRate: outRate),
                                     params: params)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: srcFormat)

        // Spoken cues for guided runs, mixed in the same graph so speech never
        // touches the audio session (which could reroute or restart audio).
        var player: AVAudioPlayerNode?
        let monoFormat = AVAudioFormat(standardFormatWithSampleRate: outRate, channels: 1)
        if setup.speech {
            let p = AVAudioPlayerNode()
            engine.attach(p)
            engine.connect(p, to: engine.mainMixerNode, format: monoFormat)
            p.volume = 0.5
            player = p
        }

        // Input: built-in mic -> analyzer (real-time sink, no tap buffering delay).
        let inFormat = engine.inputNode.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw ProbeError.noInput }
        let analyzer = Analyzer(sampleRate: inFormat.sampleRate)
        if setup.useTap {
            let params = self.params
            engine.inputNode.installTap(onBus: 0, bufferSize: 256, format: inFormat) { buffer, _ in
                guard let data = buffer.floatChannelData?[0] else { return }
                analyzer.process(data, count: Int(buffer.frameLength), params: params)
            }
        } else {
            let sink = Self.makeSink(analyzer: analyzer, params: params)
            engine.attach(sink)
            engine.connect(engine.inputNode, to: sink, format: inFormat)
        }

        engine.prepare()
        try engine.start()
        player?.play()

        self.engine = engine
        self.speechPlayer = player
        self.speechFormat = player == nil ? nil : monoFormat
        self.analyzer = analyzer
        outputRate = outRate
        inputRate = inFormat.sampleRate
    }

    func stop() {
        engine?.stop()
        engine = nil
        analyzer = nil
        speechPlayer = nil
        speechFormat = nil
    }

    /// Seconds of mic audio processed since the engine started — the same
    /// clock as `DemodBlock.t`, so event markers line up with the data.
    var currentTime: Double { analyzer?.currentTime ?? 0 }

    /// Peak raw mic sample since the last call (diagnostics).
    func takeRawPeak() -> Float {
        guard let a = analyzer else { return -1 }
        let p = a.rawPeak
        a.rawPeak = 0
        return p
    }

    /// Plays a pre-rendered speech buffer. Returns false if the format no
    /// longer matches (e.g. the output rate changed after a restart).
    @discardableResult
    func play(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let player = speechPlayer, let fmt = speechFormat,
              buffer.format.sampleRate == fmt.sampleRate,
              buffer.format.channelCount == fmt.channelCount else { return false }
        player.scheduleBuffer(buffer, at: nil, options: .interrupts)
        return true
    }

    func drain() -> [DemodBlock] {
        analyzer?.drain() ?? []
    }

    func setTones(left: [Double], right: [Double]) {
        params.setTones(left: left, right: right)
    }

    // Built in static functions so the real-time closures never capture
    // actor-isolated state.

    private static func makeSource(format: AVAudioFormat, generator: Generator,
                                   params: SharedParams) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let right = buffers.count > 1
                ? buffers[1].mData?.assumingMemoryBound(to: Float.self) ?? left
                : left
            generator.render(frames: Int(frameCount), params: params, left: left, right: right)
            return noErr
        }
    }

    private static func makeSink(analyzer: Analyzer, params: SharedParams) -> AVAudioSinkNode {
        AVAudioSinkNode { _, frameCount, inputData -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            guard let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            analyzer.process(data, count: Int(frameCount), params: params)
            return noErr
        }
    }
}
