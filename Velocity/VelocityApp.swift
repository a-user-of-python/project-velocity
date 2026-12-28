// VelocityApp.swift — app entry. Landscape, fullscreen, 120 Hz capable
// (CADisableMinimumFrameDurationOnPhone in Info.plist).
import SwiftUI
import UIKit

@main
struct VelocityApp: App {
    init() {
        UIApplication.shared.isIdleTimerDisabled = true
    }
    var body: some Scene {
        WindowGroup {
            ContentView()
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
        }
    }
}
