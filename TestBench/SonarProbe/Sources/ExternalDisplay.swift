import SwiftUI
import UIKit

/// Gives the glasses (an external display) their own scene instead of a
/// mirror of the phone. iOS asks the app delegate which configuration to
/// use for each new scene; the external-display role gets GlassesSceneDelegate.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Diagnostics: what screens and scenes iOS reports, every 2 s for 3 minutes.
        for i in 0..<90 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 2) {
                let screens = UIScreen.screens.map {
                    String(format: "%.0fx%.0f%@", $0.bounds.width, $0.bounds.height,
                           $0.mirrored == nil ? "" : " mirrored")
                }
                let scenes = application.connectedScenes.map {
                    "\($0.session.role.rawValue.replacingOccurrences(of: "UIWindowSceneSessionRole", with: ""))/\($0.activationState.rawValue)"
                }
                print("[display] t=\(i * 2)s screens=\(screens) scenes=\(scenes) captured=\(UIScreen.main.isCaptured)")
            }
        }
        NotificationCenter.default.addObserver(forName: UIScreen.didConnectNotification, object: nil, queue: .main) { n in
            print("[display] UIScreen didConnect \((n.object as? UIScreen)?.bounds.size ?? .zero)")
        }
        NotificationCenter.default.addObserver(forName: UIScreen.didDisconnectNotification, object: nil, queue: .main) { _ in
            print("[display] UIScreen didDisconnect")
        }
        // Keep the screen on while the app is open: a locked phone can't
        // give the glasses their own scene.
        application.isIdleTimerDisabled = true
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // A fresh configuration either way: returning session.configuration
        // for the main window makes SwiftUI's scene delegate recurse forever.
        print("[display] scene requested: \(session.role.rawValue)")
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowExternalDisplayNonInteractive {
            config.delegateClass = GlassesSceneDelegate.self
        }
        return config
    }
}

final class GlassesSceneDelegate: NSObject, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let host = UIHostingController(rootView: GlassesView(model: ProbeModel.shared))
        host.view.backgroundColor = .black
        window.rootViewController = host
        window.isHidden = false
        self.window = window
        let size = windowScene.screen.bounds.size
        print(String(format: "[display] glasses connected %.0fx%.0f", size.width, size.height))
        ProbeModel.shared.glassesConnected = true
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        print("[display] glasses disconnected")
        window = nil
        ProbeModel.shared.glassesConnected = false
    }
}

/// What the glasses show. Black is transparent on the VITURE's optics, so
/// only the marks are visible over the real world.
struct GlassesView: View {
    @ObservedObject var model: ProbeModel

    /// Which marker to aim at in this calibration step: -1 left, +1 right, nil none.
    private var target: Double? {
        switch model.calPhase {
        case "cal_cap_centre": return -1     // turning right: object moves to the left marker
        case "cal_cap_centre2": return 1     // turning left: object moves to the right marker
        default: return nil
        }
    }

    private var instruction: String {
        switch model.calPhase {
        case "cal_look": return "Put an object in the cross. Keep still."
        case "cal_cap_centre": return "Turn RIGHT until the object sits on the bright line ◀"
        case "cal_cap_right", "cal_cap_left": return "Back to centre: object in the cross"
        case "cal_cap_centre2": return "▶ Turn LEFT until the object sits on the bright line"
        case "cal_cap_centre3": return "Look around: the red dot should stay on the object"
        default: return model.guidedStatus ?? ""
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let cx = w / 2, cy = h / 2
            let optics = GlassesOptics(width: w, height: h, diagonalFOV: model.glassesDiagonalFOV)
            let mark = optics.x(forYaw: ProbeModel.calibrationAngle)   // offset in points

            ZStack {
                Color.black
                if model.screenMode {
                    VirtualScreen(model: model, optics: optics, centre: CGPoint(x: cx, y: cy))
                } else {
                calibrationMarks(cx: cx, cy: cy, mark: mark, optics: optics)
                }
                VStack(spacing: 10) {
                    Spacer()
                    Text(model.screenMode && model.calPhase == nil ? "" : instruction)
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white)
                    if let yaw = model.sonarYaw {
                        Text(Self.angleText(yaw, rough: false))
                            .font(.system(size: 28).monospacedDigit())
                            .foregroundStyle(.gray)
                    } else if let yaw = model.roughYaw, model.isRunning {
                        Text(Self.angleText(yaw, rough: true))
                            .font(.system(size: 28).monospacedDigit())
                            .foregroundStyle(.gray)
                    }
                }
                .padding(.bottom, 40)
            }
            .frame(width: w, height: h)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func calibrationMarks(cx: Double, cy: Double, mark: Double, optics: GlassesOptics) -> some View {
                // Centre crosshair.
                Path { p in
                    p.move(to: CGPoint(x: cx - 30, y: cy)); p.addLine(to: CGPoint(x: cx + 30, y: cy))
                    p.move(to: CGPoint(x: cx, y: cy - 30)); p.addLine(to: CGPoint(x: cx, y: cy + 30))
                }
                .stroke(Color.white, lineWidth: 3)

                // Calibration markers at ±calibrationAngle; the one to aim at is bright.
                ForEach([-1.0, 1.0], id: \.self) { side in
                    let active = target == side
                    let dim = target != nil && !active
                    Path { p in
                        p.move(to: CGPoint(x: cx + side * mark, y: cy - (active ? 200 : 120)))
                        p.addLine(to: CGPoint(x: cx + side * mark, y: cy + (active ? 200 : 120)))
                    }
                    .stroke(active ? Color.yellow : Color.green.opacity(dim ? 0.25 : 1),
                            lineWidth: active ? 8 : 4)
                }

                // World-locked dot: where the "straight ahead" object should be.
                if let yaw = model.sonarYaw, abs(yaw) < 60 {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 22, height: 22)
                        .position(x: cx + optics.x(forYaw: yaw), y: cy)
                }
    }

    static func angleText(_ yaw: Double, rough: Bool) -> String {
        let dir = abs(yaw) < 1 ? "" : (yaw > 0 ? " left" : " right")
        return String(format: "%@head %.0f°%@", rough ? "rough: " : "", abs(yaw), dir)
    }
}

/// A 16:9 screen fixed in the room straight ahead (world yaw 0), drawn where
/// the sonar says it should be. Moves opposite to head turns.
struct VirtualScreen: View {
    @ObservedObject var model: ProbeModel
    let optics: GlassesOptics
    let centre: CGPoint
    /// Angular width of the virtual screen.
    static let widthDeg = 30.0

    var body: some View {
        let yaw = model.sonarYaw ?? 0
        let half = Self.widthDeg / 2
        // A world point at angle φ (positive = right) appears at x(yaw + φ).
        let xl = optics.x(forYaw: yaw - half), xr = optics.x(forYaw: yaw + half)
        let w = xr - xl, h = w * 9 / 16
        let x = centre.x + (xl + xr) / 2
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            ZStack {
                LinearGradient(colors: [Color(red: 0.1, green: 0.2, blue: 0.5), Color(red: 0.3, green: 0.1, blue: 0.4)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                // Grid so small jitter is visible.
                Path { p in
                    for i in 1..<16 { let gx = w * Double(i) / 16; p.move(to: CGPoint(x: gx, y: 0)); p.addLine(to: CGPoint(x: gx, y: h)) }
                    for i in 1..<9 { let gy = h * Double(i) / 9; p.move(to: CGPoint(x: 0, y: gy)); p.addLine(to: CGPoint(x: w, y: gy)) }
                }
                .stroke(Color.white.opacity(0.15), lineWidth: 1)
                // Moving ball: stands in for video motion.
                Circle()
                    .fill(Color.orange)
                    .frame(width: h * 0.12, height: h * 0.12)
                    .position(x: w * (0.5 + 0.38 * sin(t * 0.9)), y: h * (0.5 + 0.32 * sin(t * 1.3)))
                VStack(spacing: 6) {
                    Text("SonarProbe 3DoF")
                        .font(.system(size: h * 0.09, weight: .bold))
                    Text(model.isCalibrated ? "this screen should stay put in the room" : "not calibrated")
                        .font(.system(size: h * 0.045))
                        .opacity(0.8)
                }
                .foregroundStyle(.white)
                // Edge markers to aim at.
                HStack {
                    Rectangle().fill(Color.yellow).frame(width: 8)
                    Spacer()
                    Rectangle().fill(Color.yellow).frame(width: 8)
                }
            }
            .frame(width: w, height: h)
            .overlay(Rectangle().stroke(Color.white, lineWidth: 4))
        }
        .frame(width: w, height: h)
        .position(x: x, y: centre.y)
    }
}

/// Maps head yaw to a horizontal offset on the glasses' display, from the
/// display's diagonal field of view and aspect ratio (VITURE Pro 2: 50°).
struct GlassesOptics {
    let width: Double
    let height: Double
    let diagonalFOV: Double

    /// tan of half the horizontal field of view.
    var tanHalfH: Double {
        let tanHalfDiag = tan(diagonalFOV / 2 * .pi / 180)
        return tanHalfDiag * width / (width * width + height * height).squareRoot()
    }

    /// Positive yaw = head turned left, so a straight-ahead object appears to
    /// the right of centre.
    func x(forYaw yaw: Double) -> Double {
        width / 2 * tan(yaw * .pi / 180) / tanHalfH
    }
}

/// iOS 27+: the system only offers an external-display scene to a presented
/// view controller that registers a scene accessory; otherwise it mirrors.
/// Put `GlassesAccessoryRegistrar()` somewhere in the main UI.
struct GlassesAccessoryRegistrar: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController { RegistrarViewController() }
    func updateUIViewController(_ vc: UIViewController, context: Context) {}

    final class RegistrarViewController: UIViewController {
        private var registration: AnyObject?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            if #available(iOS 27.0, *) {
                let config = UISceneConfiguration(name: "Glasses",
                                                  sessionRole: .windowExternalDisplayNonInteractive)
                config.delegateClass = GlassesSceneDelegate.self
                registration = registerSceneAccessory(.externalNonInteractive(sceneConfiguration: config))
                print("[display] scene accessory registered")
            }
        }
    }
}
