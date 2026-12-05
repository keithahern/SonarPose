import SwiftUI

@main
struct SonarProbeApp: App {
    /// Gives the glasses their own scene (see ExternalDisplay.swift).
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
