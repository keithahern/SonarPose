import Charts
import SonarPose
import SwiftUI

struct TuneView: View {
    @StateObject private var model = TrackerModel()
    @State private var showScreen = false

    var body: some View {
        NavigationStack {
            Form {
                controlSection
                if model.source == .sonar {
                    routeSection
                    jitterSection
                    smoothingSection
                    calibrationSection
                    signalSection
                }
            }
            .navigationTitle("SonarPose")
        }
        .fullScreenCover(isPresented: $showScreen) {
            ScreenView(source: model.activeSource) { showScreen = false }
        }
    }

    private var controlSection: some View {
        Section {
            Picker("Head tracking", selection: $model.source) {
                ForEach(TrackerModel.Source.allCases) { Text($0.rawValue).tag($0) }
            }
            .disabled(model.isRunning)
            HStack {
                Button(model.isRunning ? "Stop" : "Start") {
                    Task { if model.isRunning { model.stop() } else { await model.start() } }
                }
                .buttonStyle(.borderedProminent)
                Spacer()
                Button("Recenter") { model.recenter() }.disabled(!model.isRunning)
                Spacer()
                Button("3DoF screen") { showScreen = true }.disabled(!model.isRunning)
            }
            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red)
            }
            if model.source == .sonar {
                HStack {
                    Button(model.recordingName == nil ? "Record" : "Stop recording") {
                        Task { if model.recordingName == nil { await model.startRecording() } else { model.stopRecording() } }
                    }
                    .disabled(!model.isRunning)
                    if model.recordingName != nil {
                        Spacer()
                        Button("Mark") { model.mark("mark") }
                    }
                }
                if let status = model.recordingStatus {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var routeSection: some View {
        Section("Audio route") {
            if let route = model.route {
                Text("Out: " + route.outputs.joined(separator: ", ")).font(.caption.monospaced())
                Text("In: " + route.inputs.joined(separator: ", ")).font(.caption.monospaced())
                Text(String(format: "System volume %.0f%%%@", route.systemVolume * 100,
                            route.otherAudioPlaying ? " · other audio playing" : ""))
                    .font(.caption)
                if route.systemVolume < 0.25 {
                    Label("Low volume also makes the tones quieter; tracking may suffer.",
                          systemImage: "speaker.wave.1").foregroundStyle(.orange).font(.footnote)
                }
                if !route.outputIsExternal {
                    Label("Audio is going to the phone speaker, not the glasses.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.footnote)
                }
            } else {
                Text("Not started").foregroundStyle(.secondary)
            }
        }
    }

    private var jitterSection: some View {
        Section {
            if let d = model.diagnostics {
                LabeledContent("Yaw (smoothed)", value: String(format: "%+.1f°", d.yawDegrees))
                LabeledContent("Pitch (experimental)", value: String(format: "%+.1f°", d.pitchDegrees))
                LabeledContent("Tracking", value: d.isTracking ? String(format: "yes · quality %.0f%%", d.quality * 100) : "lost")
            }
            Chart {
                ForEach(model.history) { s in
                    LineMark(x: .value("t", s.t), y: .value("°", s.raw), series: .value("s", "Raw"))
                        .foregroundStyle(by: .value("s", "Raw"))
                        .opacity(0.5)
                    LineMark(x: .value("t", s.t), y: .value("°", s.smoothed), series: .value("s", "Smoothed"))
                        .foregroundStyle(by: .value("s", "Smoothed"))
                }
            }
            .chartXAxis(.hidden)
            .chartYAxisLabel("yaw °")
            .frame(height: 200)
        } header: {
            Text("Yaw")
        } footer: {
            Text("Hold still: the smoothed line should be nearly flat while raw jitters. Turn: smoothed should follow without lagging far behind.")
        }
    }

    private var smoothingSection: some View {
        Section("Smoothing") {
            Picker("Preset", selection: $model.preset) {
                ForEach(SmoothingPreset.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if let d = model.diagnostics {
                LabeledContent("Outliers rejected", value: "\(d.rejectedMeasurements)")
            }
        }
    }

    private var calibrationSection: some View {
        Section {
            Button("I'm looking 30° to my left") { model.calibrate(degrees: 30) }
                .disabled(!model.isRunning)
            Button("I'm looking 30° to my right") { model.calibrate(degrees: -30) }
                .disabled(!model.isRunning)
            if let message = model.calibrationMessage {
                Text(message).font(.footnote)
            }
        } header: {
            Text("Calibrate yaw")
        } footer: {
            Text("Face forward and tap Recenter, then turn your head to a mark 30° away and tap the matching button. Saved for next time.")
        }
    }

    private var signalSection: some View {
        Section("Signal") {
            Toggle("Automatic tone level", isOn: $model.automaticLevel)
            LabeledContent("Tone level", value: String(format: "%.0f dBFS", model.toneLevel))
            Slider(value: $model.toneLevel, in: -40 ... -6, step: 1)
                .disabled(model.automaticLevel)
            Picker("Phone mic", selection: $model.microphone) {
                ForEach(SonarHeadTracker.MicrophonePosition.allCases, id: \.self) {
                    Text($0.rawValue.capitalized).tag($0)
                }
            }
            if let d = model.diagnostics {
                ForEach(d.tones) { tone in
                    LabeledContent(String(format: "%@ %.1f kHz", tone.side == .left ? "L" : "R",
                                          Double(tone.frequency) / 1000)) {
                        HStack(spacing: 6) {
                            Text(String(format: "SNR %.0f dB", tone.snrDB)).monospacedDigit()
                            Circle()
                                .fill(tone.isValid ? (tone.snrDB > 20 ? Color.green : Color.yellow) : Color.red)
                                .frame(width: 10, height: 10)
                        }
                    }
                }
                LabeledContent("Noise floor", value: String(format: "%.0f dBFS", d.noiseLevelDB))
                LabeledContent("Clock drift removed", value: String(format: "%.2f mm/s", d.driftRateMMPerSecond))
            }
        }
    }
}
