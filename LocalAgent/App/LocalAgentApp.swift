import SwiftUI
import UIKit

@main
@MainActor
struct LocalAgentApp: App {
    @UIApplicationDelegateAdaptor(LocalAgentAppDelegate.self) private var appDelegate
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
        }
    }
}
