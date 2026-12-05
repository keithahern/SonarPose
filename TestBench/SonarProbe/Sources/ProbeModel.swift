import AVFoundation
import CoreMotion
import SwiftUI
import UIKit

struct HistSample: Identifiable {
    let t: Double
    let diff: Double
    let common: Double
    var id: Double { t }
}

struct SweepResult: Identifiable {
    let freq: Double
    let levelDB: Double
    var id: Double { freq }
}

@MainActor
final class ProbeModel: ObservableObject {
    /// One model shared by the phone UI and the glasses display.
    static let shared = ProbeModel()
    /// Angle of the calibration markers on the glasses, degrees.
    static let calibrationAngle = 20.0
    static let speedOfSound = 343.0 // m/s at ~20 °C
    static let sweepFrequencies: [Double] = [
        1_000, 5_000, 10_000, 15_000, 16_000, 17_000, 18_000, 18_500,
        19_000, 19_500, 20_000, 20_500, 21_000, 21_500, 22_000,
    ]

    let engine = ProbeEngine()
    let face = FaceTracker()
    private var faceYawZero = 0.0, facePitchZero = 0.0
    private let motion = CMMotionManager()

    // MARK: Published state

    @Published var isRunning = false
    @Published var isSweeping = false
    @Published var statusMessage: String? {
        didSet { if let statusMessage { print("[status] \(statusMessage)") } }
    }
    @Published var routeDescription = "Not started"
    @Published var rateDescription = ""
    @Published var outputLooksWrong = false
    @Published var micSources: [String] = []
    @Published var selectedMicSource = ""

    @Published var amplitudeDB: Double = -20 {
        didSet { engine.params.amplitude = Float(pow(10, amplitudeDB / 20)) }
    }
    @Published var audibleMix = false {
        didSet { engine.params.audibleMix = audibleMix }
    }
    @Published var tonePreset = TonePreset.wide {
        didSet { tonesL = tonePreset.left; tonesR = tonePreset.right; applyTones() }
    }
    @Published private(set) var tonesL = TonePreset.wide.left
    @Published private(set) var tonesR = TonePreset.wide.right
    /// Tones per side that passed the fade/slip checks in the latest block.
    @Published var validL = 0
    @Published var validR = 0

    @Published var levelL = -120.0
    @Published var levelR = -120.0
    @Published var noiseLevel = -120.0
    @Published var leftMM = 0.0
    @Published var rightMM = 0.0
    @Published var history: [HistSample] = []
    @Published var sweepResults: [SweepResult] = []
    @Published var phoneYaw = 0.0
    @Published var phonePitch = 0.0
    @Published var phoneRoll = 0.0
    @Published var exportURL: URL?
    @Published var isGuided = false
    @Published var guidedStatus: String? {
        didSet { if let guidedStatus { print("[guided] \(guidedStatus)") } }
    }
    @Published var lastRunFolder: String?

    // MARK: Glasses display and calibration

    @Published var glassesConnected = false
    /// VITURE Pro 2: 50° diagonal. Override with `-fov 52`.
    var glassesDiagonalFOV: Double = {
        let v = UserDefaults.standard.double(forKey: "fov")
        return v > 0 ? v : 50
    }()
    /// Calibrated head yaw from the sonar, degrees, positive = turned left.
    /// nil until calibrated.
    @Published var sonarYaw: Double?
    /// Head yaw with a default scale, for live feedback before calibrating.
    @Published var roughYaw: Double?
    /// Current calibration step (event name), for the glasses display.
    @Published var calPhase: String?
    /// Show the world-locked virtual screen in the glasses (3DoF test).
    @Published var screenMode = false {
        didSet { if screenMode != oldValue { mark(screenMode ? "screen_on" : "screen_off") } }
    }
    var isCalibrated: Bool { kLeft != nil && kRight != nil }
    /// mm of L-R per degree, typical from face-tracked runs (positive = left).
    static let defaultMMPerDeg = 1.5
    /// L-R (mm) at the calibrated centre, and mm per degree for left and
    /// right turns (signed so that yaw = (diff - centre) / k).
    private var calCentre = 0.0
    private(set) var kLeft: Double? = UserDefaults.standard.object(forKey: "kLeft") as? Double
    private(set) var kRight: Double? = UserDefaults.standard.object(forKey: "kRight") as? Double
    private var recentDiff: [(t: Double, d: Double)] = []
    private var calCaptures: [String: Double] = [:]

    var diffMM: Double { leftMM - rightMM }
    /// True when the mic is delivering exact zeros (dB() floors at -140).
    var inputIsSilent: Bool { levelL <= -139.9 && levelR <= -139.9 && noiseLevel <= -139.9 }
    var commonMM: Double { (leftMM + rightMM) / 2 }
    var snrL: Double { levelL - noiseLevel }
    var snrR: Double { levelR - noiseLevel }
    var sweepReference: Double? { sweepResults.first(where: { $0.freq == 1_000 })?.levelDB }

    // MARK: Private state

    private var drainTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var lastRestart = Date.distantPast

    private var trackGeneration = -1
    private var trackerL = SideTracker()
    private var trackerR = SideTracker()
    private var burst = NoiseBurstDetector()
    /// Display smoothing of the calibrated yaw (EMA). 60 ms cut the screen's
    /// jitter from 1.9° to 0.8° (screen3) with no measurable lag.
    static let yawSmoothingTau = 0.06
    private var smoothYaw: Double?
    private var lastBurst = false
    private var blockCounter = 0

    private var sweepCollectGeneration: Int?
    private var sweepCollect: [Double] = []

    private var csvRows: [String] = []
    private var pendingEvents: [String] = []
    private var eventLog: [(t: Double, label: String)] = []
    private var guidedCancelled = false
    private lazy var speech = SpeechRenderer()
    private let maxCSVRows = 100 * 60 * 10 // 10 minutes at 100 Hz

    private var yaw = 0.0, pitch = 0.0, roll = 0.0, yawZero = 0.0

    init() {
        engine.params.amplitude = Float(pow(10, amplitudeDB / 20))
        engine.setTones(left: tonesL, right: tonesR)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshRoute() }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange,
                                            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleConfigurationChange() }
        })
    }

    // MARK: Start / stop

    func start() async {
        let granted = await AVAudioApplication.requestRecordPermission()
        guard granted else {
            statusMessage = "Microphone permission denied — enable it in Settings."
            return
        }
        do {
            try engine.start()
        } catch {
            statusMessage = "Audio failed to start: \(error.localizedDescription)"
            return
        }
        statusMessage = nil
        isRunning = true
        lastRestart = Date()
        resetTracking()
        mark("engine_start")
        refreshRoute()
        startMotion()
        startDrainLoop()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() {
        drainTask?.cancel()
        drainTask = nil
        engine.stop()
        motion.stopDeviceMotionUpdates()
        face.stop()
        isRunning = false
        isSweeping = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func restart() {
        guard isRunning else { return }
        lastRestart = Date()
        do {
            try engine.start()
            resetTracking()
            refreshRoute()
            mark("engine_restart")
        } catch {
            statusMessage = "Audio restart failed: \(error.localizedDescription)"
        }
    }

    private func handleConfigurationChange() {
        // Restarting can itself trigger a change notification; debounce.
        guard isRunning, Date().timeIntervalSince(lastRestart) > 0.5 else { return }
        restart()
    }

    // MARK: Controls

    func zero() {
        trackerL.zero()
        trackerR.zero()
        leftMM = 0
        rightMM = 0
        yawZero = yaw
        let f = face.pose
        if f.tracked { faceYawZero = f.yaw; facePitchZero = f.pitch }
        calCentre = 0
        recentDiff.removeAll()
        history.removeAll()
        mark("zero")
    }

    func selectMicSource(_ name: String) {
        let session = AVAudioSession.sharedInstance()
        guard let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }),
              let source = mic.dataSources?.first(where: { $0.dataSourceName == name }),
              mic.selectedDataSource?.dataSourceName != name
        else { return }
        try? mic.setPreferredDataSource(source)
        try? session.setPreferredInput(mic)
        mark("mic=\(name)")
        restart()
    }

    /// Use a custom tone set (e.g. from launch arguments).
    func setCustomTones(left: [Double], right: [Double]) {
        tonesL = left
        tonesR = right
        applyTones()
    }

    private func applyTones() {
        guard !isSweeping else { return }
        engine.setTones(left: tonesL, right: tonesR)
        mark("tones=" + Self.hzList(tonesL) + "/" + Self.hzList(tonesR))
    }

    static func hzList(_ f: [Double]) -> String {
        f.map { String(format: "%.0f", $0) }.joined(separator: ";")
    }

    /// Adds an event marker, timestamped on the same clock as the data rows.
    /// It also goes in the `event` column of the next CSV row.
    func mark(_ label: String) {
        let clean = label.replacingOccurrences(of: ",", with: ";")
        eventLog.append((engine.currentTime, clean))
        print(String(format: "[mark] %.2f %@", engine.currentTime, clean))
        pendingEvents.append(clean)
    }

    func runSweep() {
        Task { await performSweep() }
    }

    func performSweep() async {
        guard isRunning, !isSweeping else { return }
        isSweeping = true
        sweepResults = []
        mark("sweep_start")
        let nyquistLimit = engine.outputRate * 0.47
        for f in Self.sweepFrequencies where f < nyquistLimit {
            guard isRunning else { break }
            engine.setTones(left: [f], right: [f])
            sweepCollectGeneration = nil
            try? await Task.sleep(for: .milliseconds(250)) // settle
            sweepCollect = []
            sweepCollectGeneration = engine.params.generation
            try? await Task.sleep(for: .milliseconds(400)) // measure
            let sorted = sweepCollect.sorted()
            let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
            sweepResults.append(SweepResult(freq: f, levelDB: Self.dB(median)))
            mark(String(format: "sweep %.0f Hz %.1f dBFS", f, Self.dB(median)))
        }
        sweepCollectGeneration = nil
        isSweeping = false
        mark("sweep_end")
        applyTones()
    }

    // MARK: Guided run

    /// Runs a scripted test: applies the settings, optionally sweeps, then
    /// speaks each step through the glasses and marks it in the log. Saves
    /// the run to Documents/runs/ so it can be pulled with devicectl.
    func runGuided(_ config: GuidedConfig) async {
        guard !isGuided else { return }
        isGuided = true
        guidedCancelled = false
        defer { isGuided = false }

        // Calibration needs the markers. iOS only gives the glasses their own
        // scene when they're plugged in while the app runs, so wait for that.
        if config.script.calibrates {
            // Start fresh: no stale scales while calibrating.
            kLeft = nil; kRight = nil; sonarYaw = nil
        }
        if config.script.calibrates && !glassesConnected {
            guidedStatus = "Waiting for glasses: unplug and replug them now."
            while !glassesConnected && !guidedCancelled {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !guidedCancelled else { guidedStatus = "Stopped."; return }
            try? await Task.sleep(for: .seconds(2)) // let the audio route settle
        }

        if let preset = config.tonePreset { tonePreset = preset }
        if let l = config.tonesL, let r = config.tonesR { setCustomTones(left: l, right: r) }
        if let db = config.levelDB { amplitudeDB = db }
        audibleMix = config.audible
        if !isRunning { await start() }
        guard isRunning else {
            guidedStatus = "Could not start audio: \(statusMessage ?? "unknown error")"
            return
        }
        if let mic = config.mic { selectMicSource(mic) }
        if config.face {
            if FaceTracker.isSupported { face.start() } else { mark("face_unsupported") }
        }
        try? await Task.sleep(for: .seconds(1))

        // Watchdog: all-zero input means iOS isn't giving us the mic.
        if inputIsSilent {
            print("[guided] mic input silent, restarting audio")
            restart()
            try? await Task.sleep(for: .seconds(1.5))
        }
        let micSilent = inputIsSilent

        csvRows.removeAll()
        eventLog.removeAll()
        pendingEvents.removeAll()
        mark("guided_start script=\(config.script.rawValue)")
        let volume = AVAudioSession.sharedInstance().outputVolume
        mark(String(format: "volume=%.0f%%", volume * 100))
        if volume < 0.4 { print(String(format: "[status] phone volume is low (%.0f%%): tones will be weak", volume * 100)) }
        if micSilent { mark("input_silent") }
        refreshRoute()

        let steps = config.script.steps
        var audio: [String: AVAudioPCMBuffer] = [:]
        guidedStatus = "Preparing voice cues…"
        let prepStart = Date()
        if let format = engine.speechFormat {
            for phrase in Set(steps.map(\.say) + ["Starting in three seconds."]) {
                if let buffer = await speech.render(phrase, to: format) { audio[phrase] = buffer }
            }
        }
        print(String(format: "[guided] voice cues: %d rendered in %.1f s",
                     audio.count, Date().timeIntervalSince(prepStart)))
        if audio.isEmpty { mark("speech_unavailable") }

        if config.sweep {
            guidedStatus = "Frequency sweep…"
            await performSweep()
        }

        guidedStatus = "Starting in three seconds."
        if let b = audio["Starting in three seconds."] { engine.play(b) }
        try? await Task.sleep(for: .seconds(3))
        zero()

        let clock = ContinuousClock()
        let t0 = clock.now
        for step in steps {
            try? await Task.sleep(until: t0 + .seconds(step.t), clock: clock)
            guard isRunning, !guidedCancelled else { mark("aborted"); break }
            guidedStatus = step.say
            mark(step.event)
            if step.event.hasPrefix("cal_cap_") { calibrationCapture(step.event) }
            calPhase = config.script.calibrates && step.event != "end" ? step.event : nil
            // The screen test shows the virtual screen once calibrated, and leaves it on.
            if config.script == .screen && step.event == "cal_cap_centre3" && kLeft != nil {
                screenMode = true
            }
            if let b = audio[step.say], !engine.play(b) { mark("speech_format_mismatch") }
        }

        try? await Task.sleep(for: .seconds(1)) // let the last blocks drain
        drain()
        face.stop()
        calCaptures.removeAll()
        calPhase = nil
        saveRun(config)
        let warning = micSilent ? " WARNING: mic input was silent." : ""
        guidedStatus = (guidedCancelled ? "Stopped. Saved " : "Done. Saved ")
            + (lastRunFolder ?? "") + warning
    }

    // MARK: Diagnostics

    /// Tries several audio setups for ~3 s each and prints the mic level and
    /// session state for each, so a silent mic can be diagnosed from the Mac
    /// (launch with `-diag 1` and `--console`).
    func runDiagnostics() async {
        let perm = AVAudioApplication.shared.recordPermission
        diagLog("[diag] recordPermission=\(perm == .granted ? "granted" : perm == .denied ? "DENIED" : "undetermined")")
        if perm != .granted {
            _ = await AVAudioApplication.requestRecordPermission()
        }
        let app = AVAudioApplication.shared
        diagLog("[diag] isInputMuted=\(app.isInputMuted) otherAudioPlaying=\(AVAudioSession.sharedInstance().isOtherAudioPlaying)")
        if app.isInputMuted {
            do { try app.setInputMuted(false); diagLog("[diag] unmuted input") }
            catch { diagLog("[diag] unmute failed: \(error.localizedDescription)") }
        }
        var setups: [(String, EngineSetup)] = []
        setups.append(("A current", EngineSetup()))
        setups.append(("B no speech node", EngineSetup(speech: false)))
        setups.append(("C tap capture", EngineSetup(speech: false, useTap: true)))
        setups.append(("D mode default", EngineSetup(mode: .default, speech: false)))
        setups.append(("E no options", EngineSetup(options: [], speech: false)))
        setups.append(("F no mic preference", EngineSetup(speech: false, preferBuiltInMic: false)))
        setups.append(("G videoRecording", EngineSetup(mode: .videoRecording, speech: false)))

        for (name, setup) in setups {
            engine.setup = setup
            do {
                try engine.start()
            } catch {
                diagLog("[diag] \(name): start failed: \(error.localizedDescription)")
                continue
            }
            isRunning = true
            startDrainLoop()
            _ = engine.takeRawPeak()
            try? await Task.sleep(for: .seconds(3))
            let peak = engine.takeRawPeak()
            diagLog("[diag] \(name): rawPeak=\(peak) inputMuted=\(AVAudioApplication.shared.isInputMuted)")
            let s = AVAudioSession.sharedInstance()
            let route = s.currentRoute
            diagLog(String(format: "[diag] %@: L=%.1f R=%.1f noise=%.1f", name, levelL, levelR, noiseLevel)
                  + " | inputAvailable=\(s.isInputAvailable) inCh=\(s.inputNumberOfChannels) gain=\(s.inputGain)"
                  + " | out=\(route.outputs.map { $0.portType.rawValue }) in=\(route.inputs.map { "\($0.portType.rawValue)/\($0.selectedDataSource?.dataSourceName ?? "-")" })"
                  + " | \(setup)")
            drainTask?.cancel()
            engine.stop()
            isRunning = false
            levelL = -120; levelR = -120; noiseLevel = -120
        }
        engine.setup = EngineSetup()
        diagLog("[diag] done")
    }

    /// Prints and appends to Documents/diag.txt (readable without --console).
    private func diagLog(_ line: String) {
        print(line)
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("diag.txt")
        let text = line + "\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Median L-R over the last 1.5 s, stored under the event name. After the
    /// last capture, works out the centre and the left/right scales.
    private func calibrationCapture(_ event: String) {
        drain()
        guard let latest = recentDiff.last?.t else { mark("cal_no_data"); return }
        let v = recentDiff.filter { $0.t >= latest - 1.5 }.map(\.d).sorted()
        let median = v[v.count / 2]
        calCaptures[event] = median
        print(String(format: "[cal] %@ L-R=%.2f mm (%d blocks)", event, median, v.count))
        guard event == "cal_cap_centre3",
              let c1 = calCaptures["cal_cap_centre"], let r = calCaptures["cal_cap_right"],
              let c2 = calCaptures["cal_cap_centre2"], let l = calCaptures["cal_cap_left"]
        else { return }
        let c3 = median
        let a = Self.calibrationAngle
        let kR = ((c1 + c2) / 2 - r) / a   // yaw -a at the right turn
        let kL = (l - (c2 + c3) / 2) / a   // yaw +a at the left turn
        // Reject if the centre wandered more than half the calibration angle.
        let drift = abs(c3 - c1) / ((abs(kL) + abs(kR)) / 2)
        let ok = abs(kL) > 0.2 && abs(kR) > 0.2 && kL.sign == kR.sign && drift < a / 2
        mark(String(format: "calibrated kL=%.3f kR=%.3f centre=%.2f drift=%.2f%@",
                    kL, kR, c3, c3 - c1, ok ? "" : " REJECTED"))
        guard ok else {
            statusMessage = String(format: "Calibration looks wrong (kL=%.2f, kR=%.2f mm/°). Try again.", kL, kR)
            return
        }
        kLeft = kL; kRight = kR; calCentre = c3
        UserDefaults.standard.set(kL, forKey: "kLeft")
        UserDefaults.standard.set(kR, forKey: "kRight")
    }

    /// Head yaw from L-R using the calibration, or nil.
    private func yawFromDiff(_ d: Double) -> Double? {
        guard let kL = kLeft, let kR = kRight else { return nil }
        let x = d - calCentre
        let left = x / kL
        return left >= 0 ? left : x / kR
    }

    func stopGuided() {
        guidedCancelled = true
    }

    private func saveRun(_ config: GuidedConfig) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        var name = formatter.string(from: Date()) + "-" + config.script.rawValue
        if let label = config.label, !label.isEmpty { name += "-" + label }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("runs").appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try csvText().write(to: dir.appendingPathComponent("data.csv"), atomically: true, encoding: .utf8)

            var events = "t_s,event\n"
            for e in eventLog { events += String(format: "%.3f,", e.t) + e.label + "\n" }
            try events.write(to: dir.appendingPathComponent("events.csv"), atomically: true, encoding: .utf8)

            if !sweepResults.isEmpty {
                var sweep = "freq_hz,level_dbfs,rel_1k_db\n"
                let ref = sweepReference ?? 0
                for r in sweepResults {
                    sweep += String(format: "%.0f,%.2f,%.2f\n", r.freq, r.levelDB, r.levelDB - ref)
                }
                try sweep.write(to: dir.appendingPathComponent("sweep.csv"), atomically: true, encoding: .utf8)
            }

            let meta = """
            script: \(config.script.rawValue)
            label: \(config.label ?? "")
            tones: L \(Self.hzList(tonesL)) / R \(Self.hzList(tonesR)) Hz
            level: \(amplitudeDB) dBFS
            audible chord: \(audibleMix)
            face tracking: \(config.face)
            calibration: kL \(kLeft.map { String(format: "%.3f", $0) } ?? "-") kR \(kRight.map { String(format: "%.3f", $0) } ?? "-") mm/deg, centre \(String(format: "%.2f", calCentre)) mm
            glasses display: \(glassesConnected), fov \(glassesDiagonalFOV)°
            phone volume: \(String(format: "%.0f%%", AVAudioSession.sharedInstance().outputVolume * 100))
            mic: \(selectedMicSource)
            \(routeDescription)
            \(rateDescription)
            """
            try meta.write(to: dir.appendingPathComponent("meta.txt"), atomically: true, encoding: .utf8)
            lastRunFolder = "runs/" + name
        } catch {
            statusMessage = "Saving run failed: \(error.localizedDescription)"
        }
    }

    private func csvText() -> String {
        var text = "t_s,left_dbfs,right_dbfs,noise_dbfs,left_mm,right_mm,diff_mm,common_mm,left_valid,right_valid,naive_diff_mm,phone_yaw_deg,phone_pitch_deg,phone_roll_deg,left_tones_dbfs,right_tones_dbfs,left_tones_mm,right_tones_mm,face_tracked,face_yaw_deg,face_pitch_deg,face_roll_deg,face_x_mm,face_y_mm,face_z_mm,sonar_yaw_deg,event\n"
        text.reserveCapacity(csvRows.count * 95)
        for row in csvRows { text += row; text += "\n" }
        return text
    }

    func exportCSV() {
        let text = csvText()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sonarprobe-\(Int(Date().timeIntervalSince1970)).csv")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            exportURL = url
        } catch {
            statusMessage = "CSV write failed: \(error.localizedDescription)"
        }
    }

    // MARK: Processing

    private func startDrainLoop() {
        drainTask?.cancel()
        drainTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.drain()
                try? await Task.sleep(for: .milliseconds(16)) // ~60 Hz for the glasses
            }
        }
    }

    private func resetTracking() {
        trackGeneration = -1
        trackerL.reset(toneCount: 0)
        trackerR.reset(toneCount: 0)
        burst.reset()
        smoothYaw = nil
        history.removeAll()
    }

    private func drain() {
        let blocks = engine.drain()
        guard !blocks.isEmpty else { return }

        var newLevelL = levelL, newLevelR = levelR, newNoise = noiseLevel
        var newLeftMM = leftMM, newRightMM = rightMM
        var newValidL = validL, newValidR = validR
        var newHistory: [HistSample] = []
        var newYaw = sonarYaw
        var newRough = roughYaw

        for b in blocks {
            if isSweeping {
                if let gen = sweepCollectGeneration, b.generation == gen {
                    sweepCollect.append(b.left.first?.amp ?? 0)
                }
                continue
            }

            if b.generation != trackGeneration {
                trackGeneration = b.generation
                trackerL.reset(toneCount: b.left.count)
                trackerR.reset(toneCount: b.right.count)
            }
            // Path got longer -> signal arrives later -> phase decreases.
            let frozen = burst.update(noiseDB: Self.dB(b.ampNoise))
            if frozen && !lastBurst { mark("noise_burst") }
            lastBurst = frozen
            trackerL.update(b.left, noiseAmp: b.ampNoise, frozen: frozen)
            trackerR.update(b.right, noiseAmp: b.ampNoise, frozen: frozen)
            newLeftMM = trackerL.mm
            newRightMM = trackerR.mm
            newLevelL = Self.dB(b.left.map(\.amp).max() ?? 0)
            newLevelR = Self.dB(b.right.map(\.amp).max() ?? 0)
            newNoise = Self.dB(b.ampNoise)
            newValidL = trackerL.validCount
            newValidR = trackerR.validCount
            // Ungated single-tone tracking (middle tone each side), for comparison.
            let naiveDiff = (trackerL.naiveMM(b.left.count / 2) ?? 0) - (trackerR.naiveMM(b.right.count / 2) ?? 0)
            let f = face.pose
            let d = newLeftMM - newRightMM
            recentDiff.append((b.t, d))
            if let raw = yawFromDiff(d) {
                let a = 1 - exp(-0.01 / Self.yawSmoothingTau)
                smoothYaw = smoothYaw.map { $0 + a * (raw - $0) } ?? raw
            } else {
                smoothYaw = nil
            }
            newYaw = smoothYaw
            newRough = d / Self.defaultMMPerDeg

            blockCounter += 1
            if blockCounter % 100 == 0 { // once a second, for watching runs from the Mac
                print(String(format: "[level] t=%.1f L=%.1f R=%.1f noise=%.1f L-R=%.1f mm common=%.1f mm valid=%d/%d naiveL-R=%.1f face=%@ yaw=%.1f pitch=%.1f dist=%.0f",
                             b.t, newLevelL, newLevelR, newNoise,
                             newLeftMM - newRightMM, (newLeftMM + newRightMM) / 2,
                             newValidL, newValidR, naiveDiff,
                             f.tracked ? "yes" : "no", f.yaw - faceYawZero, f.pitch - facePitchZero, f.z)
                      + (newYaw.map { String(format: " sonarYaw=%.1f", $0) } ?? ""))
            }
            if blockCounter % 4 == 0 { // 25 Hz for the chart
                newHistory.append(HistSample(t: b.t,
                                             diff: newLeftMM - newRightMM,
                                             common: (newLeftMM + newRightMM) / 2))
            }

            let toneDB = { (rs: [ToneReading]) in rs.map { String(format: "%.2f", Self.dB($0.amp)) }.joined(separator: ";") }
            // Each tone's own ungated, uncorrected displacement since zero, for
            // replaying tracker variants offline.
            let toneMM = { (t: SideTracker, n: Int) in
                (0..<n).map { String(format: "%.3f", t.naiveMM($0) ?? 0) }.joined(separator: ";")
            }
            csvRows.append(String(format: "%.3f,%.2f,%.2f,%.2f,%.3f,%.3f,%.3f,%.3f,%d,%d,%.3f,%.2f,%.2f,%.2f,",
                                  b.t, newLevelL, newLevelR, newNoise,
                                  newLeftMM, newRightMM, newLeftMM - newRightMM,
                                  (newLeftMM + newRightMM) / 2, newValidL, newValidR, naiveDiff,
                                  (yaw - yawZero) * 180 / .pi, pitch * 180 / .pi, roll * 180 / .pi)
                           + toneDB(b.left) + "," + toneDB(b.right) + ","
                           + toneMM(trackerL, b.left.count) + "," + toneMM(trackerR, b.right.count) + ","
                           + (f.tracked ? String(format: "1,%.2f,%.2f,%.2f,%.1f,%.1f,%.1f,",
                                                 f.yaw - faceYawZero, f.pitch - facePitchZero, f.roll,
                                                 f.x, f.y, f.z) : "0,,,,,,,")
                           + (newYaw.map { String(format: "%.2f", $0) } ?? "") + ","
                           + pendingEvents.joined(separator: "|"))
            pendingEvents.removeAll()
        }
        if let latest = recentDiff.last?.t { recentDiff.removeAll { $0.t < latest - 3 } }
        if csvRows.count > maxCSVRows { csvRows.removeFirst(csvRows.count - maxCSVRows) }

        if !isSweeping {
            levelL = newLevelL
            levelR = newLevelR
            noiseLevel = newNoise
            leftMM = newLeftMM
            rightMM = newRightMM
            validL = newValidL
            validR = newValidR
            sonarYaw = newYaw
            roughYaw = newRough
            if !newHistory.isEmpty {
                var h = history
                h.append(contentsOf: newHistory)
                if let latest = h.last?.t { h.removeAll { $0.t < latest - 10 } }
                history = h
            }
        }
        phoneYaw = (yaw - yawZero) * 180 / .pi
        phonePitch = pitch * 180 / .pi
        phoneRoll = roll * 180 / .pi
    }

    static func dB(_ amplitude: Double) -> Double {
        20 * log10(max(amplitude, 1e-7))
    }

    // MARK: Phone motion (torso reference when the phone is in a pocket)

    private func startMotion() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 50
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] data, _ in
            guard let self, let a = data?.attitude else { return }
            self.yaw = a.yaw
            self.pitch = a.pitch
            self.roll = a.roll
        }
    }

    // MARK: Route display

    func refreshRoute() {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute
        let outs = route.outputs.map { "\($0.portName) [\($0.portType.rawValue)]" }
            .joined(separator: ", ")
        let ins = route.inputs.map { port -> String in
            var s = "\(port.portName) [\(port.portType.rawValue)]"
            if let ds = port.selectedDataSource { s += " · \(ds.dataSourceName)" }
            return s
        }.joined(separator: ", ")
        routeDescription = "Out: \(outs.isEmpty ? "none" : outs)\nIn: \(ins.isEmpty ? "none" : ins)"
        outputLooksWrong = route.outputs.contains {
            $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver
        }
        rateDescription = String(format: "out %.0f Hz · in %.0f Hz · IO buffer %.1f ms",
                                 engine.outputRate, engine.inputRate,
                                 session.ioBufferDuration * 1000)

        if let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            micSources = mic.dataSources?.map(\.dataSourceName) ?? []
            if let current = (mic.selectedDataSource ?? mic.preferredDataSource)?.dataSourceName {
                selectedMicSource = current
            }
        }
    }
}
