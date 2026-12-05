import AVFoundation
import SceneKit
import SonarPose
import SwiftUI
import UniformTypeIdentifiers

/// A world-locked virtual screen: the camera follows your head, the screen
/// stays put. The glasses mirror the phone, so this is what you see in them.
struct ScreenView: View {
    let source: HeadPoseSource
    let onDone: () -> Void

    @State private var player: AVPlayer?
    @State private var showImporter = false
    @State private var showControls = true

    var body: some View {
        ZStack(alignment: .top) {
            SceneHost(source: source, player: player)
                .ignoresSafeArea()
                .onTapGesture { showControls.toggle() }
            if showControls {
                HStack {
                    Button("Done", action: onDone)
                    Spacer()
                    Button("Recenter") { source.recenter() }
                    Spacer()
                    Button("Choose video") { showImporter = true }
                    if let player {
                        Spacer()
                        Button(player.timeControlStatus == .playing ? "Pause" : "Play") {
                            player.timeControlStatus == .playing ? player.pause() : player.play()
                        }
                    }
                }
                .padding()
                .background(.ultraThinMaterial)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.movie]) { result in
            guard case let .success(url) = result, url.startAccessingSecurityScopedResource() else { return }
            let p = AVPlayer(url: url)
            p.play()
            player = p
            showControls = false
        }
        .onDisappear { player?.pause() }
    }
}

private struct SceneHost: UIViewRepresentable {
    let source: HeadPoseSource
    let player: AVPlayer?

    func makeCoordinator() -> Coordinator { Coordinator(source: source) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.delegate = context.coordinator
        view.isPlaying = true          // render every frame
        view.preferredFramesPerSecond = 60
        view.backgroundColor = .black
        view.antialiasingMode = .multisampling4X
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.source = source
        context.coordinator.setContent(player)
    }

    final class Coordinator: NSObject, SCNSceneRendererDelegate {
        var source: HeadPoseSource
        let scene = SCNScene()
        let camera = SCNNode()
        private let screen: SCNNode
        private weak var currentPlayer: AVPlayer?
        /// Approximate time from render to photons in the glasses.
        private let displayLatency = 0.03

        init(source: HeadPoseSource) {
            self.source = source
            let cam = SCNCamera()
            cam.fieldOfView = 46        // roughly XR-glasses FOV
            cam.zNear = 0.05
            camera.camera = cam
            scene.rootNode.addChildNode(camera)

            let plane = SCNPlane(width: 3.2, height: 1.8)  // 16:9, ~3 m away
            plane.firstMaterial?.diffuse.contents = Coordinator.testPattern()
            plane.firstMaterial?.lightingModel = .constant
            plane.firstMaterial?.isDoubleSided = true
            screen = SCNNode(geometry: plane)
            screen.position = SCNVector3(0, 0, -3)
            scene.rootNode.addChildNode(screen)

            // Markers every 30° so head motion is visible beyond the screen.
            for deg in stride(from: -150, through: 180, by: 30) where deg != 0 {
                let label = SCNText(string: "\(deg)°", extrusionDepth: 0)
                label.font = .systemFont(ofSize: 10)
                label.flatness = 0.1
                label.firstMaterial?.diffuse.contents = UIColor.gray
                label.firstMaterial?.lightingModel = .constant
                let node = SCNNode(geometry: label)
                node.scale = SCNVector3(0.025, 0.025, 0.025)
                let r = 3.0, a = Double(deg) * .pi / 180
                node.position = SCNVector3(Float(-sin(a) * r), -0.1, Float(-cos(a) * r))
                node.eulerAngles.y = Float(a)
                scene.rootNode.addChildNode(node)
            }
            super.init()
        }

        func setContent(_ player: AVPlayer?) {
            guard player !== currentPlayer else { return }
            currentPlayer = player
            screen.geometry?.firstMaterial?.diffuse.contents = player ?? Coordinator.testPattern()
        }

        // Render thread: read the latest pose, predicted to when this frame is seen.
        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            guard let pose = source.pose(at: CACurrentMediaTime() + displayLatency) else { return }
            camera.simdOrientation = pose.simdQuaternion
        }

        static func testPattern() -> UIImage {
            let size = CGSize(width: 1600, height: 900)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                UIColor(white: 0.12, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                UIColor(white: 0.35, alpha: 1).setStroke()
                let path = UIBezierPath()
                for x in stride(from: 0, through: size.width, by: 100) {
                    path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                }
                for y in stride(from: 0, through: size.height, by: 100) {
                    path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                }
                path.lineWidth = 2
                path.stroke()
                let text = "SonarPose · choose a video" as NSString
                text.draw(at: CGPoint(x: 520, y: 420),
                          withAttributes: [.font: UIFont.boldSystemFont(ofSize: 48), .foregroundColor: UIColor.white])
            }
        }
    }
}
