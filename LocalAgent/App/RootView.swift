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
        TabView(selection: $bindableApp.selectedTab) {
            ChatView()
                .tabItem {
                    Label("Chat", systemImage: "bubble.left.and.bubble.right.fill")
                }
                .tag(AppTab.chat)

            ModelsView()
                .tabItem {
                    Label("Models", systemImage: "cpu.fill")
                }
                .tag(AppTab.models)

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                .tag(AppTab.settings)
        }
        .tint(Theme.accent)
        .preferredColorScheme(app.settings.appearance.colorScheme)
        .task {
            await app.bootstrap()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                app.persistNow()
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
                        app.selectedTab = .models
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
