import Foundation
import SwiftUI

/// Settings for one specific model. Every model keeps its own runtime and
/// generation configuration, so nothing here affects other models.
struct ModelSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    let model: LocalModel

    @State private var showAdvanced = false
    @State private var isDraggingContext = false

    private var runtime: PerModelSettings {
        app.settings.settings(for: model)
    }

    private var compatibility: ModelCompatibility {
        DeviceCapabilities.compatibility(for: model)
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

    // MARK: Context slider

    private var contextUpperBound: Int {
        if app.engine.readyModelID == model.id,
           let caps = app.engine.capabilities,
           caps.maxContextTokens > 0 {
            return max(1024, caps.maxContextTokens)
        }
        return max(1024, model.maxContextTokens)
    }

    /// Highest 1K-aligned context size supported by the bundle.
    private var contextSliderMax: Int {
        let upper = contextUpperBound
        let aligned = (upper / 1024) * 1024
        return max(1024, aligned)
    }

    private var isContextAdjustable: Bool {
        if app.engine.readyModelID == model.id,
           let caps = app.engine.capabilities,
           !caps.isDynamicContext,
           caps.maxContextTokens > 0 {
            return false
        }
        return contextSliderMax > 1024
    }

    private var contextSliderBinding: Binding<Double> {
        Binding(
            get: {
                Double(min(max(runtime.contextTokens, 1024), contextSliderMax))
            },
            set: { newValue in
                let stepped = Int((newValue / 1024).rounded()) * 1024
                let tokens = min(contextSliderMax, max(1024, stepped))
                app.settings.updateSettings(for: model) { $0.contextTokens = tokens }
                if !isDraggingContext {
                    reloadIfSelected()
                }
            }
        )
    }

    private func contextShortLabel(_ tokens: Int) -> String {
        if tokens >= 1024, tokens % 1024 == 0 {
            return "\(tokens / 1024)K"
        }
        return "\(tokens.formatted())"
    }

    private func contextValueLabel(_ tokens: Int) -> String {
        if tokens >= 1024, tokens % 1024 == 0 {
            return "\(tokens / 1024)K tokens"
        }
        return "\(tokens.formatted()) tokens"
    }

    @ViewBuilder private var contextControl: some View {
        if isContextAdjustable {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Context window")
                    Spacer()
                    Text(contextValueLabel(runtime.contextTokens))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Theme.secondaryLabel)
                }
                Slider(
                    value: contextSliderBinding,
                    in: 1024...Double(max(1024, contextSliderMax)),
                    step: 1024,
                    onEditingChanged: { editing in
                        isDraggingContext = editing
                        if !editing {
                            reloadIfSelected()
                        }
                    }
                )
                .tint(Theme.accent)

                HStack {
                    Text("1K")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Theme.tertiaryLabel)
                    Spacer()
                    Text("\(contextShortLabel(contextSliderMax)) max")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Theme.tertiaryLabel)
                }
            }
        } else {
            HStack {
                Text("Context window")
                Spacer()
                Text("\(contextValueLabel(contextSliderMax)) (fixed)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.secondaryLabel)
            }
        }
    }

    // MARK: Other bindings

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
                            Text("\(model.sizeLabel) · up to \(contextShortLabel(model.maxContextTokens)) context\(model.isExperimental ? " · Experimental" : "")")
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
                    contextControl

                    Picker("Compute backend", selection: binding(\.backendPreference)) {
                        ForEach(BackendPreference.allCases) { preference in
                            Text(preference.title).tag(preference)
                        }
                    }
                    .onChange(of: runtime.backendPreference) { _, _ in
                        reloadIfSelected()
                    }

                    Toggle("MTP speed boost", isOn: binding(\.speculativeDecodingEnabled))
                        .onChange(of: runtime.speculativeDecodingEnabled) { _, _ in
                            reloadIfSelected()
                        }
                } header: {
                    Text("Runtime")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if isContextAdjustable {
                            Text("Drag the context slider to any size from 1K to \(contextShortLabel(contextSliderMax)) tokens in 1K steps. It reloads \(model.name) when you let go if it is active.")
                        } else {
                            Text("This bundle has a fixed \(contextValueLabel(contextSliderMax)) context window.")
                        }
                        Text("Backend and MTP changes reload \(model.name) immediately if it is active. Everything on this screen is saved only for this model.")
                        if model.isGPUOnly {
                            Text("This Gemma bundle is GPU-only and needs a physical iPhone or iPad with Metal.")
                        }
                        if DeviceCapabilities.isSimulator {
                            Text("The Simulator always runs on CPU.")
                        }
                    }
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
