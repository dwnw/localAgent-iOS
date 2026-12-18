import Foundation
import SwiftUI

struct SettingsView: View {
    var body: some View {
        Form {
            AgentSettingsSection()
            GeneralSettingsSection()
            DataSettingsSection()
            AboutSettingsSection()
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - Agent

struct AgentSettingsSection: View {
    @Environment(AppModel.self) private var app

    private var apiKeyBinding: Binding<String> {
        Binding(
            get: {
                let current = app.settings
                return current.searchProvider == .brave ? current.braveAPIKey : current.tavilyAPIKey
            },
            set: { newValue in
                if app.settings.searchProvider == .brave {
                    app.settings.braveAPIKey = newValue
                } else {
                    app.settings.tavilyAPIKey = newValue
                }
            }
        )
    }

    var body: some View {
        @Bindable var settings = app.settings
        Section {
            Toggle("Web tools", isOn: $settings.agentModeEnabled)

            Picker("Search provider", selection: $settings.searchProvider) {
                ForEach(SearchProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            }

            if settings.searchProvider.requiresKey {
                SecureField(settings.searchProvider.keyPlaceholder, text: apiKeyBinding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Button {
                Task { @MainActor in await app.testWebSearch() }
            } label: {
                HStack {
                    Text("Test web search")
                    Spacer()
                    if app.isTestingSearch {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(app.isTestingSearch || app.isTestingResearch)

            Button {
                Task { @MainActor in await app.testDeepResearch() }
            } label: {
                HStack {
                    Text("Test deep research")
                    Spacer()
                    if app.isTestingResearch {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(app.isTestingSearch || app.isTestingResearch)

            NavigationLink {
                SystemPromptView()
            } label: {
                HStack {
                    Text("System prompt")
                    Spacer()
                    Text(settings.customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Default" : "Custom")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryLabel)
                }
            }
        } header: {
            Text("Agent")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(settings.agentModeEnabled
                     ? "The model can search the web, read pages and check the time. Only those requests leave your device."
                     : "Web tools are off. The model can chat and reason, but cannot search or read pages.")
                Text(settings.searchProvider.footnote)
                if let signup = settings.searchProvider.signupURL {
                    Link("Get a \(settings.searchProvider.title) API key", destination: signup)
                }
            }
        }
    }
}

// MARK: - General

struct GeneralSettingsSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        Section {
            Toggle("Auto-load selected model on launch", isOn: $settings.autoLoadModel)

            Picker("Theme", selection: $settings.appearance) {
                ForEach(AppearanceSetting.allCases) { option in
                    Text(option.title).tag(option)
                }
            }

            Toggle("Haptics", isOn: $settings.hapticsEnabled)
        } header: {
            Text("General")
        } footer: {
            Text("Context window, compute backend, MTP, thinking, sampling and response length are configured per model. Open Models and tap a model or its gear to change them.")
        }
    }
}

// MARK: - Data

struct DataSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var confirmClearChats = false
    @State private var confirmResetSettings = false

    var body: some View {
        Section {
            LabeledContent("Models on device", value: ModelFormat.bytes(app.modelManager.totalStorageBytes))

            Button("Clear all chats", role: .destructive) {
                confirmClearChats = true
            }

            Button("Reset settings", role: .destructive) {
                confirmResetSettings = true
            }
        } header: {
            Text("Data")
        } footer: {
            Text("Chats stay on this device. Downloaded models are excluded from backups.")
        }
        .confirmationDialog("Clear all chats?", isPresented: $confirmClearChats, titleVisibility: .visible) {
            Button("Delete all chats", role: .destructive) {
                app.clearAllChats()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every conversation and memory note will be removed from this device. Models and settings stay.")
        }
        .confirmationDialog("Reset all settings?", isPresented: $confirmResetSettings, titleVisibility: .visible) {
            Button("Reset settings", role: .destructive) {
                app.resetSettings()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Agent, general and per-model settings return to their defaults. Chats and downloaded models are kept.")
        }
    }
}

// MARK: - About

struct AboutSettingsSection: View {
    var body: some View {
        Section {
            HStack(spacing: 12) {
                BrandMark(size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("LocalAgent")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Text("Version 1.4.0")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryLabel)
                }
                Spacer()
            }
            .padding(.vertical, 2)

            LabeledContent("Runtime", value: "LiteRT-LM 0.21.0")
            LabeledContent("Inference", value: "On-device")

            if let docs = URL(string: "https://ai.google.dev/edge/litert-lm/swift") {
                Link(destination: docs) {
                    HStack {
                        Text("LiteRT-LM documentation")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.tertiaryLabel)
                    }
                }
            }
        } header: {
            Text("About")
        } footer: {
            Text("LocalAgent never sends chats or prompts to a server. Search queries go to your selected provider and page requests go directly to those websites. Gemma 4 and Qwen3 are Apache-2.0 licensed; LiteRT-LM is Apache-2.0 licensed.")
        }
    }
}

// MARK: - System prompt

struct SystemPromptView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        ZStack {
            Theme.groupedBackground.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Leave this empty to use LocalAgent's built-in prompt (recommended). Your text replaces the base prompt; the current date and conversation memory are still added automatically.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryLabel)
                        .lineSpacing(2)

                    ZStack(alignment: .topLeading) {
                        if settings.customSystemPrompt.isEmpty {
                            Text("Using the built-in prompt.\n\nType here to customize how LocalAgent behaves, formats answers, or uses tools…")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.tertiaryLabel)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 16)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $settings.customSystemPrompt)
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.label)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .frame(minHeight: 240, maxHeight: 300)
                            .textInputAutocapitalization(.sentences)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.secondaryBackground)
                    )

                    Button("Restore built-in prompt") {
                        settings.customSystemPrompt = ""
                    }
                    .buttonStyle(.bordered)
                    .disabled(settings.customSystemPrompt.isEmpty)

                    Text("Built-in prompt")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.secondaryLabel)
                        .padding(.top, 6)

                    Text(settings.agentModeEnabled ? SettingsStore.defaultAgentPrompt : SettingsStore.defaultChatPrompt)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Theme.secondaryLabel)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Theme.secondaryBackground)
                        )
                }
                .padding(16)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("System prompt")
        .navigationBarTitleDisplayMode(.inline)
    }
}
