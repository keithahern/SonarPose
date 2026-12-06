#if os(iOS)
import AVFoundation
import Foundation
import os
import SonarPoseCore

private let hostTicksToSeconds: Double = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return Double(info.numer) / Double(info.denom) / 1_000_000_000
}()

/// Head tracking for XR glasses with no extra hardware.
///
/// Plays inaudible tones through the glasses' left and right speakers, listens
/// with the iPhone's own microphone (e.g. in a shirt/suit pocket), and turns
/// the tones' phase changes into head yaw (and, experimentally, pitch).
///
/// ```swift
/// let tracker = SonarHeadTracker()
/// try await tracker.start()
/// // In your render loop (any thread):
/// if let pose = tracker.pose(at: displayLink.targetTimestamp) {
///     cameraNode.simdOrientation = pose.simdQuaternion
/// }
/// ```
///
/// Your app's normal audio (e.g. AVPlayer) keeps playing; the tones are mixed
/// in by the system. Requires `NSMicrophoneUsageDescription` in Info.plist.
public final class SonarHeadTracker: HeadPoseSource, @unchecked Sendable {
    public enum TrackerError: LocalizedError {
        case microphonePermissionDenied
        case noMicrophone
        case noAudioOutput
        case notRunning

        public var errorDescription: String? {
            switch self {
            case .microphonePermissionDenied: return "Microphone access was denied."
            case .noMicrophone: return "No microphone input is available."
            case .noAudioOutput: return "No audio output is available."
            case .notRunning: return "Start the tracker first."
            }
        }
    }

    public enum MicrophonePosition: String, CaseIterable, Sendable {
        case bottom, front, back
    }

    /// Where audio is going/coming from.
    public struct AudioRoute: Sendable, Equatable {
        public var outputs: [String]
        public var inputs: [String]
        /// False when output is the phone's own speaker/receiver — i.e. the
        /// glasses aren't receiving audio.
        public var outputIsExternal: Bool
        /// System output volume 0…1. It scales the tones too, so a very low
        /// volume (e.g. music turned down for bed) costs signal.
        public var systemVolume: Float
        /// Another app (Spotify, Podcasts…) is playing.
        public var otherAudioPlaying: Bool
    }

    /// When true (default) the tracker configures and activates the shared
    /// AVAudioSession, always as *mixable*, so Spotify and other apps keep
    /// playing. Set false if your app manages the session itself; it must
    /// then be `.playAndRecord` with `.mixWithOthers` (ideally mode `.measurement`).
    public var configuresAudioSession = true

    /// On `stop()`, deactivate the audio session (notifying other apps).
    /// Off by default: inside an app that plays its own sounds, deactivating
    /// would cut them. The previous category is restored either way.
    public var deactivatesSessionOnStop = false

    /// Keep the tones only as loud as needed: raise them when the signal is
    /// weak (e.g. system volume turned down), lower them when strong.
    public var automaticToneLevel = true
    /// Bounds for `automaticToneLevel` (dBFS per side).
    public var toneLevelRange: ClosedRange<Double> = -40 ... -6

    /// Current tone level (dBFS per side). Setting it is a starting point
    /// when `automaticToneLevel` is on.
    public var toneLevelDB: Double {
        get { shared.withLock { $0.toneLevelDB } }
        set {
            let synth = shared.withLock { s -> ToneSynth? in
                s.toneLevelDB = newValue
                return s.synth
            }
            synth?.levelDB = newValue
        }
    }

    private let initialConfiguration: SonarConfiguration
    private let queue = DispatchQueue(label: "SonarPose.processing", qos: .userInteractive)
    private let ring = ChunkRing()
    private let poseBroadcaster = PoseBroadcaster<HeadPose>()
    private let diagnosticsBroadcaster = PoseBroadcaster<SonarDiagnostics>()

    private struct Shared: Sendable {
        var pose: HeadPose?
        var diagnostics: SonarDiagnostics?
        var maxPrediction: Double
        var toneLevelDB: Double
        var synth: ToneSynth?
    }
    private let shared: OSAllocatedUnfairLock<Shared>

    // Processing-queue state
    private var processor: SonarPoseProcessor?
    private var recorder: SonarRecorder?
    private var lastDiagnosticsTime = 0.0
    private var lastLevelAdjustTime = 0.0
    private var timer: DispatchSourceTimer?

    // Main-thread state
    private var engine: AVAudioEngine?
    private var synth: ToneSynth?
    private var epochBase: Int64 = 0
    private var observers: [NSObjectProtocol] = []
    private var isStarted = false
    private var savedSessionState: (category: AVAudioSession.Category, mode: AVAudioSession.Mode,
                                    options: AVAudioSession.CategoryOptions)?

    public init(configuration: SonarConfiguration = SonarConfiguration()) {
        initialConfiguration = configuration
        shared = OSAllocatedUnfairLock(initialState: Shared(maxPrediction: configuration.maxPredictionInterval,
                                                            toneLevelDB: configuration.toneLevelDB))
    }

    deinit {
        timer?.cancel()
        engine?.stop()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: - HeadPoseSource

    public var latestPose: HeadPose? { shared.withLock { $0.pose } }

    public var latestDiagnostics: SonarDiagnostics? { shared.withLock { $0.diagnostics } }

    public func pose(at time: Double) -> HeadPose? {
        let (pose, maxPrediction) = shared.withLock { ($0.pose, $0.maxPrediction) }
        return pose?.predicted(to: time, maxInterval: maxPrediction)
    }

    public func poseUpdates() -> AsyncStream<HeadPose> { poseBroadcaster.stream() }

    /// Diagnostics at ~20 Hz, for tuning UIs.
    public func diagnosticsUpdates() -> AsyncStream<SonarDiagnostics> { diagnosticsBroadcaster.stream() }

    public func start() async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw TrackerError.microphonePermissionDenied
        }
        try await MainActor.run {
            try self.startEngine()
            self.installObservers()
            self.isStarted = true
        }
    }

    public func stop() {
        let work = {
            self.isStarted = false
            self.removeObservers()
            self.stopEngine()
            if self.configuresAudioSession {
                let session = AVAudioSession.sharedInstance()
                if let saved = self.savedSessionState {
                    try? session.setCategory(saved.category, mode: saved.mode, options: saved.options)
                    self.savedSessionState = nil
                }
                if self.deactivatesSessionOnStop {
                    try? session.setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    public func recenter() {
        queue.async {
            self.processor?.recenter()
            self.recorder?.mark("recenter", hostTime: self.processor?.latestDiagnostics?.timestamp ?? CACurrentMediaTime())
        }
    }

    // MARK: - Recording

    /// Records raw mic audio, the poses and events to a folder, for replaying
    /// later through `SonarRecording.replay` (tuning on real data, bug reports).
    /// About 11.5 MB a minute. Starts with the next audio buffer; the tracker
    /// must be running. The folder must not already hold a recording.
    public func startRecording(to directory: URL, notes: [String: String] = [:]) throws {
        try queue.sync {
            guard let processor else { throw TrackerError.notRunning }
            try recorder?.finish()
            var notes = notes
            let route = currentRoute
            notes["output"] = notes["output"] ?? route.outputs.joined(separator: "; ")
            notes["input"] = notes["input"] ?? route.inputs.joined(separator: "; ")
            notes["systemVolume"] = String(format: "%.2f (misreported for some routes)", route.systemVolume)
            notes["toneLevelDB"] = String(format: "%.1f", shared.withLock { $0.toneLevelDB })
            recorder = try SonarRecorder(directory: directory, configuration: processor.configuration,
                                         sampleRate: processor.sampleRate, notes: notes)
        }
    }

    /// Finishes the recording; returns its folder.
    @discardableResult
    public func stopRecording() throws -> URL? {
        try queue.sync {
            defer { recorder = nil }
            try recorder?.finish()
            return recorder?.directory
        }
    }

    public var isRecording: Bool { queue.sync { recorder != nil } }

    /// Adds a pose from an independent source (face tracking, AirPods…) to the
    /// recording, to judge sonar against. Timestamps on the host clock.
    public func recordReference(_ pose: HeadPose, source: String) {
        queue.async { self.recorder?.appendReference(pose, source: source) }
    }

    /// Adds an app event (e.g. "look_left") to the recording.
    public func recordMark(_ event: String) {
        let t = CACurrentMediaTime()
        queue.async { self.recorder?.mark(event, hostTime: t) }
    }

    // MARK: - Calibration & tuning

    /// Current calibration (save it per user, e.g. as JSON in UserDefaults).
    public var calibration: SonarCalibration {
        get { queue.sync { processor?.calibration ?? initialConfiguration.calibration } }
        set { queue.async { self.processor?.calibration = newValue } }
    }

    /// After `recenter()` facing forward, turn your head to a known angle
    /// (+ = left) and call this. Returns false if you haven't turned enough.
    @discardableResult
    public func calibrateYaw(knownDegrees: Double) -> Bool {
        queue.sync { processor?.calibrateYaw(knownDegrees: knownDegrees) ?? false }
    }

    /// Same for pitch (+ = looking up). Pitch is experimental.
    @discardableResult
    public func calibratePitch(knownDegrees: Double) -> Bool {
        queue.sync { processor?.calibratePitch(knownDegrees: knownDegrees) ?? false }
    }

    /// Change jitter/latency trade-off live.
    public func setSmoothing(_ smoothing: SmoothingConfiguration) {
        queue.async {
            self.processor?.updateSmoothing(smoothing)
            self.recorder?.mark("smoothing_changed", hostTime: CACurrentMediaTime())
        }
    }

    /// Choose which built-in mic listens (try each for the best SNR in a pocket).
    public func useMicrophone(_ position: MicrophonePosition) throws {
        let session = AVAudioSession.sharedInstance()
        guard let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else {
            throw TrackerError.noMicrophone
        }
        let wanted: AVAudioSession.Orientation
        switch position {
        case .bottom: wanted = .bottom
        case .front: wanted = .front
        case .back: wanted = .back
        }
        guard let source = mic.dataSources?.first(where: { $0.orientation == wanted }) else { return }
        try mic.setPreferredDataSource(source)
        try session.setPreferredInput(mic)
    }

    public var currentRoute: AudioRoute {
        let route = AVAudioSession.sharedInstance().currentRoute
        return AudioRoute(
            outputs: route.outputs.map { "\($0.portName) [\($0.portType.rawValue)]" },
            inputs: route.inputs.map { port in
                var s = "\(port.portName) [\(port.portType.rawValue)]"
                if let ds = port.selectedDataSource { s += " · \(ds.dataSourceName)" }
                return s
            },
            outputIsExternal: !route.outputs.isEmpty && !route.outputs.contains {
                $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver
            },
            systemVolume: AVAudioSession.sharedInstance().outputVolume,
            otherAudioPlaying: AVAudioSession.sharedInstance().isOtherAudioPlaying)
    }

    // MARK: - Engine

    private func startEngine() throws {
        stopEngine()

        let session = AVAudioSession.sharedInstance()
        if configuresAudioSession {
            // Mixable (.mixWithOthers): never pauses Spotify etc. No .duckOthers:
            // never lowers them. .measurement disables AGC/noise suppression on
            // the mic. .allowBluetoothA2DP keeps Bluetooth headphones in stereo
            // (without it iOS would drop them to low-quality call audio).
            let options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP]
            if savedSessionState == nil {
                savedSessionState = (session.category, session.mode, session.categoryOptions)
            }
            // Only touch the session if needed: every change makes iOS
            // reconfigure audio for the whole device, which other apps hear
            // as a brief dropout.
            if session.category != .playAndRecord || session.mode != .measurement
                || !session.categoryOptions.isSuperset(of: options) {
                try session.setCategory(.playAndRecord, mode: .measurement, options: options)
            }
            // No forced sample rate (the DSP works at any rate) and only a
            // moderate buffer request: both are device-wide settings.
            if session.ioBufferDuration > 0.015 {
                try? session.setPreferredIOBufferDuration(0.01)
            }
            try session.setActive(true)
            // Listen with the phone's own mic even if the glasses expose one.
            if session.currentRoute.inputs.first?.portType != .builtInMic,
               let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? session.setPreferredInput(mic)
            }
        }

        let engine = AVAudioEngine()

        // Output: tones -> main mixer -> hardware (the glasses).
        let hwOut = engine.outputNode.inputFormat(forBus: 0)
        let outRate = hwOut.sampleRate > 0 ? hwOut.sampleRate : session.sampleRate
        guard outRate > 0,
              let sourceFormat = AVAudioFormat(standardFormatWithSampleRate: outRate, channels: 2)
        else { throw TrackerError.noAudioOutput }
        let config = queue.sync { processor?.configuration ?? initialConfiguration }
        let synth = ToneSynth(configuration: config, sampleRate: outRate)
        synth.levelDB = shared.withLock { $0.toneLevelDB }
        let source = Self.makeSource(format: sourceFormat, synth: synth)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: sourceFormat)

        // Input: mic -> real-time sink -> ring -> processing queue.
        let inFormat = engine.inputNode.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw TrackerError.noMicrophone }
        queue.sync {
            // Reuse the processor across restarts so calibration and centre survive.
            if processor == nil || processor!.sampleRate != inFormat.sampleRate {
                processor = SonarPoseProcessor(configuration: config, sampleRate: inFormat.sampleRate)
            }
        }
        // A big jump in sample index makes the processor treat the restart as a
        // dropout and re-lock without losing its state.
        epochBase += 1_000_000_000
        let sink = Self.makeSink(ring: ring, epochBase: epochBase, sampleRate: inFormat.sampleRate)
        engine.attach(sink)
        engine.connect(engine.inputNode, to: sink, format: inFormat)

        engine.prepare()
        try engine.start()
        self.engine = engine
        self.synth = synth
        shared.withLock { $0.synth = synth }
        startTimer()
    }

    private func stopEngine() {
        timer?.cancel()
        timer = nil
        engine?.stop()
        engine = nil
        synth = nil
        shared.withLock { $0.synth = nil }
    }

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.processPending() }
        t.resume()
        timer = t
    }

    /// Processing queue.
    private func processPending() {
        guard let processor else { return }
        var newest: HeadPose?
        let recorder = self.recorder
        ring.drain { buffer, index, hostTime in
            recorder?.append(buffer, firstSampleIndex: index, firstSampleHostTime: hostTime)
            for pose in processor.process(buffer, firstSampleIndex: index, firstSampleHostTime: hostTime) {
                poseBroadcaster.yield(pose)
                recorder?.appendPose(pose)
                newest = pose
            }
        }
        guard let pose = newest else { return }
        let diagnostics = processor.latestDiagnostics
        shared.withLock {
            $0.pose = pose
            $0.diagnostics = diagnostics
        }
        if let diagnostics, pose.timestamp - lastDiagnosticsTime >= 0.05 {
            lastDiagnosticsTime = pose.timestamp
            diagnosticsBroadcaster.yield(diagnostics)
        }
        if let diagnostics, automaticToneLevel, pose.timestamp - lastLevelAdjustTime >= 0.5 {
            lastLevelAdjustTime = pose.timestamp
            adjustToneLevel(diagnostics)
        }
    }

    /// Processing queue. Targets ~20–30 dB SNR on the weaker side: enough to
    /// track reliably, no louder than needed (less chance anyone, or a pet,
    /// notices; more headroom for loud music).
    private func adjustToneLevel(_ d: SonarDiagnostics) {
        let left = d.tones.filter { $0.side == .left }.map(\.snrDB).max() ?? -100
        let right = d.tones.filter { $0.side == .right }.map(\.snrDB).max() ?? -100
        let weakest = min(left, right)
        let range = toneLevelRange
        let synth = shared.withLock { s -> ToneSynth? in
            var level = s.toneLevelDB
            if weakest < 20 { level += 2 } else if weakest > 30 { level -= 1 } else { return nil }
            level = min(max(level, range.lowerBound), range.upperBound)
            guard level != s.toneLevelDB else { return nil }
            s.toneLevelDB = level
            return s.synth
        }
        if let synth {
            let level = shared.withLock { $0.toneLevelDB }
            synth.levelDB = level
            recorder?.mark(String(format: "toneLevelDB=%.1f", level), hostTime: d.timestamp)
        }
    }

    // Real-time closures are built in static functions so they capture only
    // what they need (no self, no actor-isolated state).

    private static func makeSource(format: AVAudioFormat, synth: ToneSynth) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            synth.render(frames: Int(frameCount), left: left, right: right)
            return noErr
        }
    }

    private final class IndexCounter: @unchecked Sendable { var next: Int64 = 0 }

    private static func makeSink(ring: ChunkRing, epochBase: Int64, sampleRate: Double) -> AVAudioSinkNode {
        let counter = IndexCounter()
        return AVAudioSinkNode { timestamp, frameCount, inputData -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            guard let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let ts = timestamp.pointee
            let index = ts.mFlags.contains(.sampleTimeValid) ? Int64(ts.mSampleTime) : counter.next
            counter.next = index + Int64(frameCount)
            let hostTime = ts.mFlags.contains(.hostTimeValid)
                ? Double(ts.mHostTime) * hostTicksToSeconds
                : ProcessInfo.processInfo.systemUptime
            ring.write(data, count: Int(frameCount), sampleIndex: epochBase + index,
                       hostTime: hostTime, sampleRate: sampleRate)
            return noErr
        }
    }

    // MARK: - Interruptions & route changes

    private func installObservers() {
        removeObservers()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange,
                                            object: nil, queue: .main) { [weak self] note in
            guard let self, self.isStarted, (note.object as? AVAudioEngine) === self.engine else { return }
            try? self.startEngine()
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil, queue: .main) { [weak self] note in
            guard let self, self.isStarted,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            try? self.startEngine()
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isStarted else { return }
            try? self.startEngine()
        })
    }

    private func removeObservers() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
    }
}
#endif
