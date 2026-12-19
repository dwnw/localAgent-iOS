import SwiftUI
import UIKit
import Combine

extension AppearanceSetting {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var bindableApp = app
        // Chat is the root. Models and Settings are pushed on top when needed,
        // so there is no permanent bottom tab bar competing with the conversation.
        NavigationStack(path: $bindableApp.route) {
            ChatView()
                .navigationDestination(for: AppRoute.self) { route in
                    switch route {
                    case .models:
                        ModelsView()
                    case .settings:
                        SettingsView()
                    }
                }
        }
        .tint(Theme.accent)
        .preferredColorScheme(app.settings.appearance.colorScheme)
        .task {
            await app.bootstrap()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                app.appScenePhaseChanged(active: true)
            } else {
                app.persistNow()
                if phase == .background {
                    app.appScenePhaseChanged(active: false)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            app.handleMemoryWarning()
        }
        .alert(item: $bindableApp.alert) { alert in
            if alert.showsModelsButton {
                return Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    primaryButton: .default(Text("Browse Models")) {
                        app.openModels()
                    },
                    secondaryButton: .cancel(Text("Not now"))
                )
            }
            return Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("OK"))
            )
        }
    }
}
