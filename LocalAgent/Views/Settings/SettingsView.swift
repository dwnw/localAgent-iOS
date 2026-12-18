import Foundation
import SwiftUI

struct SettingsView: View {
    var body: some View {
        NavigationStack {
            Form {
                AgentSettingsSection()
                GenerationSettingsSection()
                PerformanceSettingsSection()
                AppearanceSettingsSection()
                DataSettingsSection()
                AboutSettingsSection()
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
        }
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
            Toggle(isOn: $settings.agentModeEnabled) {
                Label("Agent mode", systemImage: "globe.americas.fill")
            }
            .tint(Theme.accent)

            Picker(selection: $settings.searchProvider) {
                ForEach(SearchProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            } label: {
                Label("Search provider", systemImage: "magnifyingglass")
            }

            if settings.searchProvider.requiresKey {
                SecureField(settings.searchProvider.keyPlaceholder, text: apiKeyBinding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .privacySensitive()
            }

            Button {
                Task { @MainActor in await app.testWebSearch() }
            } label: {
                HStack {
                    Label("Test web search", systemImage: "antenna.radiowaves.left.and.right")
                    Spacer()
                    if app.isTestingSearch {
                        ProgressView().scaleEffect(0.7)
                    }
                }
            }
            .disabled(app.isTestingSearch)

            NavigationLink {
                SystemPromptView()
            } label: {
                HStack {
                    Label("System prompt", systemImage: "text.alignleft")
                    Spacer()
                    Text(settings.customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Built-in" : "Custom")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        } header: {
            Text("Agent")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text(settings.agentModeEnabled
                     ? "The model gets three on-device tools: web_search, fetch_url and current_datetime. It decides when to call them. Only search queries and page requests leave your iPhone."
                     : "Agent mode is off. The model can chat and reason, but it cannot search the web or read pages.")
                Text(settings.searchProvider.footnote)
                if let signup = settings.searchProvider.signupURL {
                    Link(destination: signup) {
                        Label("Get a \(settings.searchProvider.title) API key", systemImage: "key.fill")
                            .font(.footnote.weight(.semibold))
                    }
                }
            }
        }
        .listRowBackground(Theme.surface)
    }
}

// MARK: - Generation

struct GenerationSettingsSection: View {
    @Environment(AppModel.self) private var app

    private var supportsThinking: Bool {
        if app.isSelectedModelReady, let caps = app.engine.capabilities {
            return caps.supportsThinking
        }
        return app.selectedModel.supportsThinking
    }

    private var topKBinding: Binding<Double> {
        Binding(
            get: { Double(app.settings.topK) },
            set: { app.settings.topK = min(100, max(1, Int($0.rounded()))) }
        )
    }

    var body: some View {
        @Bindable var settings = app.settings
        Section {
            Toggle(isOn: $settings.thinkingEnabled) {
                Label("Thinking mode", systemImage: "brain.head.profile")
            }
            .tint(Theme.accentTertiary)
            .disabled(!supportsThinking)

            Picker(selection: $settings.thinkingBudget) {
                ForEach(ThinkingBudgetOption.all) { option in
                    Text(option.title).tag(option.value)
                }
            } label: {
                Label("Thinking budget", systemImage: "hourglass")
            }
            .disabled(!settings.thinkingEnabled || !supportsThinking)

            Picker(selection: $settings.maxOutputTokens) {
                ForEach(OutputBudgetOption.all) { option in
                    Text(option.title).tag(option.value)
                }
            } label: {
                Label("Max response", systemImage: "text.line.last.and.arrowtriangle.forward")
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Temperature", systemImage: "thermometer.medium")
                    Spacer()
                    Text(String(format: "%.2f", settings.temperature))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.accent)
                }
                Slider(value: $settings.temperature, in: 0...1.5, step: 0.05)
                    .tint(Theme.accent)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Top P", systemImage: "chart.bar.fill")
                    Spacer()
                    Text(String(format: "%.2f", settings.topP))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.accent)
                }
                Slider(value: $settings.topP, in: 0.5...1.0, step: 0.05)
                    .tint(Theme.accent)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Top K", systemImage: "square.grid.3x3.fill")
                    Spacer()
                    Text("\(settings.topK)")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.accent)
                }
                Slider(value: topKBinding, in: 1...100, step: 1)
                    .tint(Theme.accent)
            }
        } header: {
            Text("Reasoning & generation")
        } footer: {
            Text(supportsThinking
                 ? "Thinking lets \(app.selectedModel.name) reason before answering. It improves multi-step tasks and tool use, but uses more time and context. Lower temperature is more focused; higher is more creative."
                 : "\(app.selectedModel.name) does not advertise a thinking mode. The built-in prompt is tuned for direct answers.")
        }
        .listRowBackground(Theme.surface)
    }
}

// MARK: - Performance

struct PerformanceSettingsSection: View {
    @Environment(AppModel.self) private var app

    private var contextBinding: Binding<Int> {
        Binding(
            get: { app.effectiveContextSelection },
            set: { newValue in app.setContextTokens(newValue) }
        )
    }

    var body: some View {
        @Bindable var settings = app.settings
        Section {
            Picker(selection: $settings.backendPreference) {
                ForEach(BackendPreference.allCases) { preference in
                    Text(preference.title).tag(preference)
                }
            } label: {
                Label("Compute backend", systemImage: "cpu")
            }
            .onChange(of: settings.backendPreference) { _, _ in
                app.reloadActiveModelIfNeeded()
            }

            Picker(selection: contextBinding) {
                ForEach(app.contextOptions, id: \.self) { tokens in
                    Text("\(ModelFormat.context(tokens)) tokens\(tokens == app.selectedModel.maxContextTokens ? " · bundle max" : "")").tag(tokens)
                }
            } label: {
                Label("Context window", systemImage: "square.stack.3d.up.fill")
            }

            Toggle(isOn: $settings.speculativeDecodingEnabled) {
                Label("MTP speed boost", systemImage: "bolt.fill")
            }
            .tint(Theme.accent)
            .onChange(of: settings.speculativeDecodingEnabled) { _, _ in
                app.reloadActiveModelIfNeeded()
            }

            Toggle(isOn: $settings.autoLoadModel) {
                Label("Auto-load last model", systemImage: "power")
            }
            .tint(Theme.accent)
        } header: {
            Text("Performance")
        } footer: {
            Text("The context window is shared by the system prompt, chat history, tool results and the reply. Gemma 4 and Qwen3 mobile bundles support up to 32K tokens. Changing the backend, context window or MTP setting reloads the active model.\n\nMTP uses a built-in draft head to decode faster when the bundle supports it; otherwise it is skipped. \(DeviceCapabilities.isSimulator ? "The Simulator always runs on CPU." : "Auto uses the Metal GPU when the bundle supports it, with CPU fallback.")")
        }
        .listRowBackground(Theme.surface)
    }
}

// MARK: - Appearance

struct AppearanceSettingsSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("Theme", systemImage: "paintbrush.fill")
                Picker("Theme", selection: $settings.appearance) {
                    ForEach(AppearanceSetting.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Toggle(isOn: $settings.hapticsEnabled) {
                Label("Haptics", systemImage: "iphone.radiowaves.left.and.right")
            }
            .tint(Theme.accent)
        } header: {
            Text("Appearance")
        }
        .listRowBackground(Theme.surface)
    }
}

// MARK: - Data

struct DataSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var confirmClearChats = false
    @State private var confirmResetSettings = false

    var body: some View {
        Section {
            HStack {
                Label("Models on device", systemImage: "internaldrive")
                Spacer()
                Text(ModelFormat.bytes(app.modelManager.totalStorageBytes))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }

            Button(role: .destructive) {
                confirmClearChats = true
            } label: {
                Label("Clear all chats", systemImage: "trash")
            }

            Button(role: .destructive) {
                confirmResetSettings = true
            } label: {
                Label("Reset settings", systemImage: "arrow.counterclockwise")
            }
        } header: {
            Text("Data")
        } footer: {
            Text("Chats are stored only on this device. Models are stored in Application Support and are excluded from backups; deleting a model frees its full download size.")
        }
        .listRowBackground(Theme.surface)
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
            Text("Agent, generation, performance and appearance options return to their defaults. Chats and downloaded models are kept.")
        }
    }
}

// MARK: - About

struct AboutSettingsSection: View {
    var body: some View {
        Section {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Theme.accentGradient)
                    Image(systemName: "sparkles")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 3) {
                    Text("LocalAgent")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Version 1.0.0 · Private on-device agent")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
            }
            .padding(.vertical, 2)

            LabeledContent("Runtime", value: "LiteRT-LM 0.21.0")
            LabeledContent("Inference", value: "100% on-device")
            LabeledContent("Model format", value: ".litertlm")

            if let docs = URL(string: "https://ai.google.dev/edge/litert-lm/swift") {
                Link(destination: docs) {
                    HStack {
                        Label("LiteRT-LM Swift docs", systemImage: "book")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        } header: {
            Text("About")
        } footer: {
            Text("LocalAgent never sends your chats or prompts to a server. When the agent uses web tools, search queries go to your selected search provider and page requests go directly to those websites. Model downloads come from Hugging Face. Gemma 4 and Qwen3 are Apache-2.0 licensed; LiteRT-LM is Apache-2.0 licensed.")
        }
        .listRowBackground(Theme.surface)
    }
}

// MARK: - System prompt editor

struct SystemPromptView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Custom instructions")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)

                    Text("Leave this empty to use LocalAgent's built-in agent prompt (recommended). Your text replaces the base prompt; the current date and any conversation memory are still added automatically.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineSpacing(2)

                    ZStack(alignment: .topLeading) {
                        if settings.customSystemPrompt.isEmpty {
                            Text("Using the built-in prompt.\n\nType here to customize how LocalAgent behaves, formats answers, or uses tools…")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.textTertiary)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 16)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $settings.customSystemPrompt)
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.textPrimary)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .frame(minHeight: 250, maxHeight: 320)
                            .textInputAutocapitalization(.sentences)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Theme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Theme.border, lineWidth: 1)
                    )

                    Button("Restore built-in prompt") {
                        settings.customSystemPrompt = ""
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                    .disabled(settings.customSystemPrompt.isEmpty)

                    Text("Built-in prompt preview")
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .tracking(0.6)
                        .foregroundStyle(Theme.textTertiary)
                        .textCase(.uppercase)
                        .padding(.top, 6)

                    Text(settings.agentModeEnabled ? SettingsStore.defaultAgentPrompt : SettingsStore.defaultChatPrompt)
                        .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .padding(13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Theme.surfaceAlt)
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
