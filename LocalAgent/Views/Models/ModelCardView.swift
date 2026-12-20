import Foundation
import SwiftUI

// MARK: - Active model

enum ActiveModelMode: Equatable {
    case loading
    case ready
    case failed
}

/// A single quiet status row at the top of the Models list.
struct ActiveModelRow: View {
    @Environment(AppModel.self) private var app
    let mode: ActiveModelMode
    let model: LocalModel
    let message: String?
    let fallbackNote: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if mode == .loading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.secondaryLabel)
                } else {
                    Image(systemName: mode == .ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(mode == .ready ? Theme.green : Theme.orange)
                }
            }
            .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.label)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let fallbackNote, !fallbackNote.isEmpty {
                    Text(fallbackNote)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 6)

            if mode == .ready {
                Button("Unload") {
                    Task { @MainActor in await app.unloadActiveModel() }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.secondaryLabel)
                .buttonStyle(.plain)
                .disabled(app.isBusy)
            } else if mode == .failed {
                Button("Retry") {
                    Task { @MainActor in await app.loadSelectedModel() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Theme.accent)
                .disabled(app.isBusy)
            }
        }
        .padding(.vertical, 4)
    }

    private var title: String {
        switch mode {
        case .loading: return "Loading \(model.shortName)…"
        case .ready: return "\(model.shortName) is active"
        case .failed: return "\(model.shortName) couldn't load"
        }
    }

    private var subtitle: String {
        switch mode {
        case .loading:
            return "Loading weights on \(app.selectedBackendLabel)."
        case .ready:
            let base = "\(app.selectedBackendLabel) · \(ModelFormat.context(app.engine.contextLimit)) context"
            let tokens = app.currentContextTokens
            return tokens > 0 ? "\(base) · \(ModelFormat.tokens(tokens)) tokens used" : base
        case .failed:
            return message ?? "The model could not be loaded."
        }
    }
}

// MARK: - Model row

struct ModelRowView: View {
    @Environment(AppModel.self) private var app
    let model: LocalModel

    @State private var confirmDelete = false
    @State private var showSettings = false

    private var progress: DownloadProgress? {
        app.modelManager.progress[model.id]
    }

    private var isDownloaded: Bool {
        app.modelManager.isDownloaded(model)
    }

    private var isSelected: Bool {
        app.settings.selectedModelID == model.id
    }

    private var isActive: Bool {
        app.engine.readyModelID == model.id
    }

    private var isLoading: Bool {
        app.engine.loadState == .loading(model.id)
    }

    private var compatibility: ModelCompatibility {
        DeviceCapabilities.compatibility(for: model)
    }

    private var metaLine: String {
        var parts = [model.sizeLabel, "\(model.contextLabel) context"]
        if model.isRecommended { parts.append("Recommended") }
        if model.isGPUOnly { parts.append("GPU only") }
        if model.isExperimental { parts.append("Experimental") }
        if model.isImported { parts.append("Imported") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    showSettings = true
                } label: {
                    HStack(alignment: .center, spacing: 12) {
                        ModelIcon(family: model.family, size: 38)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.name)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.label)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(metaLine)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.secondaryLabel)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            if let warning = compatibility.warning, !isActive {
                                Text(warning)
                                    .font(.system(size: 12))
                                    .foregroundStyle(compatibility.isSevere ? Theme.orange : Theme.secondaryLabel)
                                    .lineSpacing(1.5)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(model.name), open model settings")

                trailingControl

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.secondaryLabel)
                        .frame(width: 30, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(model.name) settings")
            }

            if let progress {
                progressSection(progress)
            }
        }
        .padding(.vertical, 5)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if isDownloaded && !app.isBusy {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .contextMenu {
            Button {
                showSettings = true
            } label: {
                Label("Model settings", systemImage: "gearshape")
            }
            if isDownloaded {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete model", systemImage: "trash")
                }
                .disabled(app.isBusy)
            }
        }
        .confirmationDialog("Delete \(model.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete model", role: .destructive) {
                Task { @MainActor in await app.deleteModel(model) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(isSelected || isActive
                 ? "This unloads the model, removes its \(model.sizeLabel) download, and resets its settings."
                 : "This removes the \(model.sizeLabel) download and resets its settings.")
        }
        .onChange(of: isDownloaded) { _, downloaded in
            if downloaded, isSelected, app.settings.autoLoadModel, !app.isBusy {
                Task { @MainActor in await app.loadSelectedModel() }
            }
        }
        .sheet(isPresented: $showSettings) {
            ModelSettingsView(model: model)
                .environment(app)
        }
    }

    @ViewBuilder private var trailingControl: some View {
        if isDownloaded {
            if isActive {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Active")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Theme.green)
            } else if isSelected && isLoading {
                ProgressView()
                    .controlSize(.small)
            } else if isSelected {
                Button(app.engine.errorMessage == nil ? "Load" : "Retry") {
                    Task { @MainActor in await app.loadSelectedModel() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Theme.accent)
                .disabled(app.isBusy)
            } else {
                Button("Use") {
                    app.selectModel(model)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(Theme.accent)
                .disabled(app.isBusy)
            }
        } else if let progress {
            switch progress.phase {
            case .downloading:
                Text("\(Int(progress.fraction * 100))%")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.secondaryLabel)
            case .preparing:
                ProgressView()
                    .controlSize(.small)
            case .paused, .failed:
                EmptyView()
            }
        } else {
            Button("Get") {
                app.modelManager.startDownload(model)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(Theme.accent)
        }
    }

    @ViewBuilder private func progressSection(_ progress: DownloadProgress) -> some View {
        switch progress.phase {
        case .downloading:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress.fraction)
                    .tint(Theme.accent)
                HStack(spacing: 10) {
                    Text("\(ModelFormat.bytes(progress.bytesDownloaded)) of \(ModelFormat.bytes(progress.totalBytes))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.secondaryLabel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    Button("Pause") {
                        app.modelManager.pauseDownload(model)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
                    Button("Cancel") {
                        app.modelManager.cancelDownload(model)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondaryLabel)
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 2)

        case .preparing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.secondaryLabel)
                Text("Inspecting model bundle…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.secondaryLabel)
                Spacer(minLength: 0)
            }
            .padding(.top, 2)

        case .paused(let reason):
            VStack(alignment: .leading, spacing: 6) {
                if progress.fraction > 0 {
                    ProgressView(value: progress.fraction)
                        .tint(Theme.orange)
                }
                HStack(spacing: 10) {
                    Text(reason ?? "Paused at \(Int(progress.fraction * 100))%.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(reason == nil ? Theme.secondaryLabel : Theme.orange)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button("Resume") {
                        app.modelManager.resumeDownload(model)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
                    Button("Cancel") {
                        app.modelManager.cancelDownload(model)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondaryLabel)
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 2)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.orange)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    Button("Retry") {
                        app.modelManager.startDownload(model)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
                    Button("Cancel") {
                        app.modelManager.cancelDownload(model)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondaryLabel)
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 2)
        }
    }
}
