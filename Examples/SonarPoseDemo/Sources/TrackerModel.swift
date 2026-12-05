import Foundation
import SonarPose
import SwiftUI

struct YawSample: Identifiable {
    let t: Double
    let raw: Double
    let smoothed: Double
    var id: Double { t }
}

enum SmoothingPreset: String, CaseIterable, Identifiable {
    case off = "Off (raw)"
    case responsive = "Responsive"
    case standard = "Default"
    case steady = "Steady"
    case relaxed = "Relaxed"
    var id: String { rawValue }

    var configuration: SmoothingConfiguration {
        switch self {
        case .off: return .off
        case .responsive: return .responsive
        case .standard: return SmoothingConfiguration()
        case .steady: return .steady
        case .relaxed: return .relaxed
        }
    }
}

@MainActor
final class TrackerModel: ObservableObject {
    enum Source: String, CaseIterable, Identifiable {
        case sonar = "Sonar (glasses speakers)"
        case airPods = "AirPods"
        var id: String { rawValue }
    }

    @Published var source: Source = .sonar
    @Published var isRunning = false
    @Published var errorMessage: String?
    @Published var diagnostics: SonarDiagnostics?
    @Published var route: SonarHeadTracker.AudioRoute?
    @Published var history: [YawSample] = []
    @Published var calibrationMessage: String?
    @Published var preset: SmoothingPreset = .standard {
        didSet { sonar.setSmoothing(preset.configuration) }
    }
    @Published var toneLevel: Double = -20 {
        didSet { if !automaticLevel, toneLevel != oldValue { sonar.toneLevelDB = toneLevel } }
    }
    @Published var automaticLevel = true {
        didSet { sonar.automaticToneLevel = automaticLevel }
    }
    @Published var microphone: SonarHeadTracker.MicrophonePosition = .bottom {
        didSet { try? sonar.useMicrophone(microphone) }
    }

    let sonar: SonarHeadTracker
    let airPods = AirPodsHeadTracker()
    var activeSource: HeadPoseSource { source == .sonar ? sonar : airPods }

    private var updatesTask: Task<Void, Never>?
    private static let calibrationKey = "SonarPose.calibration"

    init() {
        var configuration = SonarConfiguration()
        if let data = UserDefaults.standard.data(forKey: Self.calibrationKey),
           let saved = try? JSONDecoder().decode(SonarCalibration.self, from: data) {
            configuration.calibration = saved
        }
        sonar = SonarHeadTracker(configuration: configuration)
    }

    func start() async {
        do {
            try await activeSource.start()
            isRunning = true
            errorMessage = nil
            history.removeAll()
            if source == .sonar {
                route = sonar.currentRoute
                startDiagnostics()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        activeSource.stop()
        updatesTask?.cancel()
        updatesTask = nil
        isRunning = false
    }

    func recenter() {
        activeSource.recenter()
        history.removeAll()
    }

    func calibrate(degrees: Double) {
        if sonar.calibrateYaw(knownDegrees: degrees) {
            let calibration = sonar.calibration
            if let data = try? JSONEncoder().encode(calibration) {
                UserDefaults.standard.set(data, forKey: Self.calibrationKey)
            }
            calibrationMessage = String(format: "Saved: %.2f° per mm", calibration.yawDegreesPerMillimeter)
        } else {
            calibrationMessage = "Not enough movement — recenter facing forward, then turn further."
        }
    }

    private func startDiagnostics() {
        updatesTask?.cancel()
        updatesTask = Task { [weak self] in
            guard let stream = self?.sonar.diagnosticsUpdates() else { return }
            var count = 0
            for await d in stream {
                guard let self else { return }
                self.diagnostics = d
                if self.automaticLevel { self.toneLevel = self.sonar.toneLevelDB }
                var h = self.history
                h.append(YawSample(t: d.timestamp, raw: d.rawYawDegrees, smoothed: d.yawDegrees))
                if let latest = h.last?.t { h.removeAll { $0.t < latest - 8 } }
                self.history = h
                count += 1
                if count % 20 == 0 { self.route = self.sonar.currentRoute }
            }
        }
    }
}
