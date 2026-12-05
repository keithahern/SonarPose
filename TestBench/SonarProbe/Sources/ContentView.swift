import Charts
import SwiftUI

struct ContentView: View {
    @ObservedObject private var model = ProbeModel.shared
    @State private var guidedScript = GuidedScript.table
    @State private var guidedFace = false
    @State private var launchConfig = GuidedConfig.fromLaunchArguments()
    @Environment(\.scenePhase) private var scenePhase
    @State private var diagStarted = false

    var body: some View {
        NavigationStack {
            Form {
                // Invisible: lets the glasses get their own scene on iOS 27+.
                GlassesAccessoryRegistrar()
                    .frame(width: 0, height: 0)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                guidedSection
                audioSection
                signalSection
                tonesSection
                trackingSection
                sweepSection
                logSection
            }
            .navigationTitle("Sonar Probe")
        }
        .onChange(of: model.selectedMicSource) { _, newValue in
            model.selectMicSource(newValue)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // Launched from the Mac with `-guided <script> …`: run it once the
            // app is active in the foreground (iOS feeds silence to apps that
            // start recording before then).
            if phase == .active, UserDefaults.standard.bool(forKey: "diag"), !diagStarted {
                diagStarted = true
                Task { await model.runDiagnostics() }
                return
            }
            guard phase == .active, let config = launchConfig else { return }
            launchConfig = nil
            guidedScript = config.script
            Task { await model.runGuided(config) }
        }
    }

    // MARK: Sections

    private var guidedSection: some View {
        Section {
            if model.isGuided {
                Text(model.guidedStatus ?? "")
                    .font(.title2.bold())
                Button("Stop guided test", role: .destructive) { model.stopGuided() }
            } else {
                Picker("Script", selection: $guidedScript) {
                    ForEach(GuidedScript.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Face-tracking reference (phone propped facing you)", isOn: $guidedFace)
                    .disabled(!FaceTracker.isSupported)
                Button("Run guided test") {
                    var config = GuidedConfig()
                    config.script = guidedScript
                    config.tonePreset = model.tonePreset
                    config.face = guidedFace
                    config.levelDB = model.amplitudeDB
                    config.audible = model.audibleMix
                    Task { await model.runGuided(config) }
                }
                .font(.headline)
                if let status = model.guidedStatus {
                    Text(status).font(.footnote)
                }
            }
            Toggle("3DoF screen in glasses", isOn: $model.screenMode)
                .disabled(!model.isCalibrated)
            if model.screenMode {
                Button("Re-centre screen here") { model.zero() }
                if !model.isRunning {
                    Button("Start audio (needed for tracking)") { Task { await model.start() } }
                }
            }
        } header: {
            Text("Guided test")
        } footer: {
            Text("A voice in the glasses tells you when to turn, nod and hold still; each step is marked in the log and the run is saved automatically.")
        }
    }

    private var audioSection: some View {
        Section("Audio route") {
            Button(model.isRunning ? "Stop" : "Start") {
                Task {
                    if model.isRunning { model.stop() } else { await model.start() }
                }
            }
            .font(.headline)

            if let message = model.statusMessage {
                Text(message).foregroundStyle(.red)
            }
            Text(model.routeDescription).font(.caption.monospaced())
            if model.isRunning {
                Text(model.rateDescription).font(.caption.monospaced())
            }
            if model.isRunning && model.outputLooksWrong {
                Label("Output is the phone speaker, not the glasses. Plug in the glasses (audio from the glasses) to test properly.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.footnote)
            }
        }
    }

    private var signalSection: some View {
        Section("Signal") {
            LabeledContent("Tone level", value: String(format: "%.0f dBFS", model.amplitudeDB))
            Slider(value: $model.amplitudeDB, in: -50 ... -6, step: 1)
            Picker("Tones", selection: $model.tonePreset) {
                ForEach(TonePreset.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(model.isSweeping)
            Toggle("Mix in audible chord (stand-in for a soundtrack)", isOn: $model.audibleMix)
            if !model.micSources.isEmpty {
                Picker("Phone mic", selection: $model.selectedMicSource) {
                    ForEach(model.micSources, id: \.self) { Text($0).tag($0) }
                }
            }
        }
    }

    private var tonesSection: some View {
        Section("Tones heard by the phone mic") {
            toneRow("Left (best of \(model.tonesL.count), \(model.validL) used)", level: model.levelL, snr: model.snrL)
            toneRow("Right (best of \(model.tonesR.count), \(model.validR) used)", level: model.levelR, snr: model.snrR)
            LabeledContent("Noise floor (19.8 kHz)",
                           value: String(format: "%.1f dBFS", model.noiseLevel))
        }
    }

    private var trackingSection: some View {
        Section {
            LabeledContent("Left / right path",
                           value: String(format: "%+.1f / %+.1f mm", model.leftMM, model.rightMM))
            LabeledContent("Difference L − R (head turn)",
                           value: String(format: "%+.1f mm", model.diffMM))
            LabeledContent("Common (nod + clock drift)",
                           value: String(format: "%+.1f mm", model.commonMM))
            LabeledContent("Phone yaw / pitch / roll",
                           value: String(format: "%+.0f° / %+.0f° / %+.0f°",
                                         model.phoneYaw, model.phonePitch, model.phoneRoll))
            Button("Zero (face forward, then tap)") { model.zero() }

            Chart {
                ForEach(model.history) { s in
                    LineMark(x: .value("Time", s.t), y: .value("mm", s.diff),
                             series: .value("Series", "L − R"))
                        .foregroundStyle(by: .value("Series", "L − R"))
                    LineMark(x: .value("Time", s.t), y: .value("mm", s.common),
                             series: .value("Series", "Common"))
                        .foregroundStyle(by: .value("Series", "Common"))
                }
            }
            .chartXAxisLabel("seconds")
            .chartYAxisLabel("mm")
            .frame(height: 220)
        } header: {
            Text("Path-length change since zero")
        } footer: {
            Text("Turning your head should swing L − R one way, then the other, and return near 0 when you face forward again. Slow drift in Common is expected.")
        }
    }

    private var sweepSection: some View {
        Section {
            Button(model.isSweeping ? "Sweeping…" : "Run frequency sweep") { model.runSweep() }
                .disabled(!model.isRunning || model.isSweeping)
            ForEach(model.sweepResults) { r in
                LabeledContent(khz(r.freq), value: sweepText(r))
            }
        } header: {
            Text("Do the glasses play ultrasound?")
        } footer: {
            Text("Plays 1–22 kHz briefly (the low steps are audible). Compare 19–21 kHz against 10 kHz.")
        }
    }

    private var logSection: some View {
        Section("Log") {
            Button("Prepare CSV") { model.exportCSV() }
            if let url = model.exportURL {
                ShareLink(item: url) { Label("Share \(url.lastPathComponent)", systemImage: "square.and.arrow.up") }
            }
        }
    }

    // MARK: Helpers

    private func toneRow(_ title: String, level: Double, snr: Double) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Text(String(format: "%.1f dBFS · SNR %.0f dB", level, snr))
                    .monospacedDigit()
                Circle()
                    .fill(snr > 20 ? Color.green : snr > 10 ? Color.yellow : Color.red)
                    .frame(width: 10, height: 10)
            }
        }
    }

    private func sweepText(_ r: SweepResult) -> String {
        if let ref = model.sweepReference {
            return String(format: "%.1f dBFS (%+.1f vs 1 kHz)", r.levelDB, r.levelDB - ref)
        }
        return String(format: "%.1f dBFS", r.levelDB)
    }

    private func khz(_ hz: Double) -> String {
        String(format: "%.1f kHz", hz / 1000)
    }
}
