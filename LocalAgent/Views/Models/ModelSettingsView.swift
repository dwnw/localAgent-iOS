import Foundation
import SwiftUI

/// Settings for one specific model. Every model keeps its own runtime and
/// generation configuration, so nothing here affects other models.
struct ModelSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    let model: LocalModel

    @State private var showAdvanced = false

    private var runtime: PerModelSettings {
        app.settings.settings(for: model)
    }

    private var compatibility: ModelCompatibility {
        DeviceCapabilities.compatibility(for: model)
    }

    private var contextOptions: [Int] {
        app.contextOptions(for: model)
    }

    private var supportsThinking: Bool {
        if app.engine.readyModelID == model.id, let caps = app.engine.capabilities {
            return caps.supportsThinking
        }
        return model.supportsThinking
    }

    private var huggingFaceURL: URL? {
        model.repo.isEmpty ? nil : URL(string: "https://huggingface.co/\(model.repo)")
    }

    private var contextSelection: Binding<Int> {
        Binding(
            get: {
                let options = contextOptions
                let current = runtime.contextTokens
                if options.contains(current) { return current }
                return options.last(where: { $0 <= current }) ?? options.first ?? current
            },
            set: { newValue in
                app.settings.updateSettings(for: model) { $0.contextTokens = newValue }
                reloadIfSelected()
            }
        )
    }

    private var topKBinding: Binding<Double> {
        Binding(
            get: { Double(runtime.topK) },
            set: { value in
                app.settings.updateSettings(for: model) {
                    $0.topK = min(100, max(1, Int(value.rounded())))
                }
            }
        )
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<PerModelSettings, Value>) -> Binding<Value> {
        Binding(
            get: { runtime[keyPath: keyPath] },
            set: { newValue in
                app.settings.updateSettings(for: model) { $0[keyPath: keyPath] = newValue }
            }
        )
    }

    private func reloadIfSelected() {
        if model.id == app.settings.selectedModelID {
            app.reloadActiveModelIfNeeded()
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        ModelIcon(family: model.family, size: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.name)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Theme.label)
                            Text("\(model.sizeLabel) · \(model.contextLabel) max context")
                                .font(.footnote)
                                .foregroundStyle(Theme.secondaryLabel)
                        }
                        Spacer(minLength: 4)
                        if app.engine.readyModelID == model.id {
                            Text("Active")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.green)
                        }
                    }
                    .padding(.vertical, 2)

                    Text(model.details)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryLabel)
                        .lineSpacing(2)

                    if let warning = compatibility.warning {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(compatibility.isSevere ? Theme.orange : Theme.secondaryLabel)
                                .padding(.top, 1)
                            Text(warning)
                                .font(.footnote)
                                .foregroundStyle(compatibility.isSevere ? Theme.orange : Theme.secondaryLabel)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let url = huggingFaceURL {
                        Link(destination: url) {
                            HStack(spacing: 8) {
                                Label("View on Hugging Face", systemImage: "link")
                                Spacer(minLength: 4)
                                Text(model.repo)
                                    .font(.caption)
                                    .foregroundStyle(Theme.tertiaryLabel)
                                    .lineLimit(1)
                            }
                        }
                    }

                    if model.isImported {
                        LabeledContent("File", value: model.fileName)
                    }
                } header: {
                    Text("Model")
                }

                Section {
                    Picker("Compute backend", selection: binding(\.backendPreference)) {
                        ForEach(BackendPreference.allCases) { preference in
                            Text(preference.title).tag(preference)
                        }
                    }
                    .onChange(of: runtime.backendPreference) { _, _ in
                        reloadIfSelected()
                    }

                    Picker("Context window", selection: contextSelection) {
                        ForEach(contextOptions, id: \.self) { tokens in
                            Text("\(ModelFormat.context(tokens)) tokens\(tokens == model.maxContextTokens ? " (max)" : "")").tag(tokens)
                        }
                    }

                    Toggle("MTP speed boost", isOn: binding(\.speculativeDecodingEnabled))
                        .onChange(of: runtime.speculativeDecodingEnabled) { _, _ in
                            reloadIfSelected()
                        }
                } header: {
                    Text("Runtime")
                } footer: {
                    Text("Saved only for \(model.name). Changing the backend, context window or MTP setting reloads this model immediately if it is the active one.\(model.isGPUOnly ? " This 128K edition is GPU-only and needs a physical device with Metal." : "")\(DeviceCapabilities.isSimulator ? " The Simulator always runs on CPU." : "")")
                }

                Section {
                    if supportsThinking {
                        Toggle("Thinking", isOn: binding(\.thinkingEnabled))
                        if runtime.thinkingEnabled {
                            Picker("Thinking budget", selection: binding(\.thinkingBudget)) {
                                ForEach(ThinkingBudgetOption.all) { option in
                                    Text(option.title).tag(option.value)
                                }
                            }
                        }
                    } else {
                        Text("\(model.name) does not support thinking mode.")
                            .font(.footnote)
                            .foregroundStyle(Theme.secondaryLabel)
                    }

                    Picker("Max response", selection: binding(\.maxOutputTokens)) {
                        ForEach(OutputBudgetOption.all) { option in
                            Text(option.title).tag(option.value)
                        }
                    }

                    DisclosureGroup("Advanced sampling", isExpanded: $showAdvanced) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Temperature")
                                Spacer()
                                Text(String(format: "%.2f", runtime.temperature))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(Theme.secondaryLabel)
                            }
                            Slider(value: binding(\.temperature), in: 0...1.5, step: 0.05)
                                .tint(Theme.accent)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Top P")
                                Spacer()
                                Text(String(format: "%.2f", runtime.topP))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(Theme.secondaryLabel)
                            }
                            Slider(value: binding(\.topP), in: 0.5...1.0, step: 0.05)
                                .tint(Theme.accent)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Top K")
                                Spacer()
                                Text("\(runtime.topK)")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(Theme.secondaryLabel)
                            }
                            Slider(value: topKBinding, in: 1...100, step: 1)
                                .tint(Theme.accent)
                        }
                    }
                } header: {
                    Text("Generation")
                } footer: {
                    Text("Thinking, response length and sampling are saved for this model and apply from its next turn without reloading.")
                }

                Section {
                    Button("Reset \(model.shortName) settings") {
                        app.settings.resetSettings(for: model)
                        reloadIfSelected()
                    }
                } footer: {
                    Text("Restores the default context, backend and generation settings for this model. Other models and app settings are unaffected.")
                }
            }
            .navigationTitle(model.shortName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
