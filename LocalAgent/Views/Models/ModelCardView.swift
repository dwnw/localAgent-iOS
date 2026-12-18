import Foundation
import SwiftUI

// MARK: - Model glyph

struct ModelGlyph: View {
    let family: ModelFamily
    var size: CGFloat = 46

    private var gradient: LinearGradient {
        switch family {
        case .gemma:
            return LinearGradient(
                colors: [Color(hex: 0x3F6CF5), Color(hex: 0x20B6CE)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .qwen:
            return LinearGradient(
                colors: [Color(hex: 0x7C4DEE), Color(hex: 0xD75BC2)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .custom:
            return LinearGradient(
                colors: [Color(hex: 0x55637E), Color(hex: 0x2E3A52)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(gradient)
            Image(systemName: family.iconName)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .stroke(Color.white.opacity(0.22), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 3)
    }
}

// MARK: - Active model banner

enum ActiveModelMode: Equatable {
    case loading
    case ready
    case failed
}

struct ActiveModelBanner: View {
    @Environment(AppModel.self) private var app
    let mode: ActiveModelMode
    let model: LocalModel
    let backend: String
    let message: String?
    let fallbackNote: String?

    private var accentColor: Color {
        switch mode {
        case .loading: return Theme.warning
        case .ready: return Theme.success
        case .failed: return Theme.danger
        }
    }

    private var iconName: String {
        switch mode {
        case .loading: return "hourglass"
        case .ready: return "checkmark.seal.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var title: String {
        switch mode {
        case .loading: return "Warming up \(model.name)…"
        case .ready: return "\(model.name) is running"
        case .failed: return "\(model.name) couldn't load"
        }
    }

    private var badgeText: String {
        switch mode {
        case .loading: return "Loading"
        case .ready: return "Active"
        case .failed: return "Error"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(accentColor.opacity(0.13))
                if mode == .loading {
                    ProgressView()
                        .scaleEffect(0.75)
                        .tint(accentColor)
                } else {
                    Image(systemName: iconName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(accentColor)
                }
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(2)
                    InfoChip(icon: nil, text: badgeText, tint: accentColor, filled: false)
                }

                Text(mode == .loading ? "Loading weights into memory on \(backend)." : "On-device · \(backend)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)

                if let message, !message.isEmpty {
                    Text(message)
                        .font(.system(size: 12.5))
                        .foregroundStyle(mode == .failed ? Theme.warning : Theme.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let fallbackNote, !fallbackNote.isEmpty {
                    Text(fallbackNote)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if mode != .loading {
                    HStack(spacing: 8) {
                        if mode == .ready {
                            Button("Open chat") {
                                app.selectedTab = .chat
                            }
                            .buttonStyle(SoftButtonStyle(tint: Theme.accent))
                            .frame(width: 104)

                            Button("Unload") {
                                Task { @MainActor in await app.unloadActiveModel() }
                            }
                            .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                            .frame(width: 88)
                        } else {
                            Button("Try again") {
                                Task { @MainActor in await app.loadSelectedModel() }
                            }
                            .buttonStyle(SoftButtonStyle(tint: Theme.accent))
                            .frame(width: 104)

                            Button("Settings") {
                                app.selectedTab = .settings
                            }
                            .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                            .frame(width: 88)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 20, highlighted: mode == .ready)
    }
}

// MARK: - Model card

struct ModelCardView: View {
    @Environment(AppModel.self) private var app
    let model: LocalModel

    @State private var confirmDelete = false

    private var progress: DownloadProgress? {
        app.modelManager.progress[model.id]
    }

    private var isDownloaded: Bool {
        app.modelManager.isDownloaded(model)
    }

    private var isSelected: Bool {
        app.settings.selectedModelID == model.id
    }

    private var compatibility: ModelCompatibility {
        DeviceCapabilities.compatibility(for: model)
    }

    private var isActiveThisModel: Bool {
        app.engine.readyModelID == model.id
    }

    private var isLoadingThisModel: Bool {
        app.engine.loadState == .loading(model.id)
    }

    private var chips: [(icon: String?, text: String, tint: Color)] {
        var result: [(icon: String?, text: String, tint: Color)] = [
            (icon: "internaldrive", text: model.sizeLabel, tint: Theme.textSecondary),
            (icon: "square.stack.3d.up.fill", text: "\(model.contextLabel) context", tint: Theme.accent)
        ]
        if model.supportsTools {
            result.append((icon: "wrench.and.screwdriver.fill", text: "Web tools", tint: Theme.accentSecondary))
        }
        if model.supportsThinking {
            result.append((icon: "brain.head.profile", text: "Thinking", tint: Theme.accentTertiary))
        }
        result.append((icon: "memorychip", text: model.ramLabel, tint: Theme.textSecondary))
        if model.isGPUOnly {
            result.append((icon: "bolt.fill", text: "Metal GPU only", tint: Theme.warning))
        }
        if model.isImported {
            result.append((icon: "shippingbox.fill", text: "Imported", tint: Theme.textSecondary))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            Text(model.details)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
            chipsView
            compatibilityRow
            actionArea
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 22, highlighted: isSelected)
        .confirmationDialog(
            "Delete \(model.name)?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete model", role: .destructive) {
                Task { @MainActor in await app.deleteModel(model) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(isSelected
                 ? "This unloads the active model and removes its \(model.sizeLabel) download from this device. You can download it again later."
                 : "This removes the \(model.sizeLabel) download from this device.")
        }
        .onChange(of: isDownloaded) { _, downloaded in
            if downloaded, isSelected, app.settings.autoLoadModel, !app.isBusy {
                Task { @MainActor in await app.loadSelectedModel() }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ModelGlyph(family: model.family, size: 46)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.name)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if model.isRecommended {
                        InfoChip(icon: "star.fill", text: "Recommended", tint: Theme.accent)
                    }
                }
                Text(model.tagline)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            if isSelected {
                ZStack {
                    Circle().fill(Theme.accentGradient)
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 24, height: 24)
                .accessibilityLabel("Selected model")
            }
        }
    }

    private var chipsView: some View {
        FlowLayout(spacing: 6) {
            ForEach(chips.indices, id: \.self) { index in
                let chip = chips[index]
                InfoChip(icon: chip.icon, text: chip.text, tint: chip.tint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var compatibilityRow: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: compatibility.isSupported
                  ? (compatibility.isIdeal ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                  : "xmark.octagon.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(compatibility.isSupported
                                 ? (compatibility.isIdeal ? Theme.success : Theme.warning)
                                 : Theme.danger)
                .padding(.top, 1)
            Text(compatibility.message)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(compatibility.isSupported
                                 ? (compatibility.isIdeal ? Theme.textTertiary : Theme.warning)
                                 : Theme.danger)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Actions

    @ViewBuilder private var actionArea: some View {
        if isDownloaded {
            downloadedActions
        } else if let progress {
            progressActions(progress)
        } else {
            downloadButton
        }
    }

    private var downloadButton: some View {
        Button {
            app.modelManager.startDownload(model)
        } label: {
            Label(
                compatibility.isSupported ? "Download · \(model.sizeLabel)" : "Needs \(model.minRAMGB) GB RAM",
                systemImage: compatibility.isSupported ? "arrow.down.circle.fill" : "xmark.octagon.fill"
            )
        }
        .buttonStyle(PrimaryButtonStyle(color: compatibility.isSupported ? nil : Theme.textTertiary))
        .disabled(!compatibility.isSupported)
    }

    @ViewBuilder private func progressActions(_ progress: DownloadProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch progress.phase {
            case .downloading:
                ProgressView(value: progress.fraction)
                    .tint(Theme.accent)
                HStack(spacing: 5) {
                    Text("\(Int(progress.fraction * 100))%")
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.accent)
                    Text("\(ModelFormat.bytes(progress.bytesDownloaded)) of \(ModelFormat.bytes(progress.totalBytes))")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 2)
                    if progress.bytesPerSecond > 1 {
                        Text(ModelFormat.speed(progress.bytesPerSecond))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    if let eta = progress.etaSeconds {
                        Text("· \(ModelFormat.duration(eta)) left")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                HStack(spacing: 8) {
                    Button("Pause") {
                        app.modelManager.pauseDownload(model)
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.accent))

                    Button("Cancel") {
                        app.modelManager.cancelDownload(model)
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                    .frame(width: 92)
                }

            case .paused(let reason):
                if progress.fraction > 0 {
                    ProgressView(value: progress.fraction)
                        .tint(Theme.warning)
                }
                Text(reason ?? (progress.bytesDownloaded > 0
                                ? "Paused at \(Int(progress.fraction * 100))% · \(ModelFormat.bytes(progress.bytesDownloaded)) of \(ModelFormat.bytes(progress.totalBytes))."
                                : "Download paused."))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(reason == nil ? Theme.textSecondary : Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        app.modelManager.resumeDownload(model)
                    } label: {
                        Label("Resume download", systemImage: "play.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle())

                    Button("Cancel") {
                        app.modelManager.cancelDownload(model)
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                    .frame(width: 92)
                }

            case .failed(let message):
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.warning)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        app.modelManager.startDownload(model)
                    } label: {
                        Label("Retry download", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryButtonStyle())

                    Button("Cancel") {
                        app.modelManager.cancelDownload(model)
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                    .frame(width: 92)
                }
            }
        }
    }

    @ViewBuilder private var downloadedActions: some View {
        if !isSelected {
            HStack(spacing: 8) {
                Button {
                    app.selectModel(model)
                } label: {
                    Label("Use model", systemImage: "arrow.right.circle.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
                deleteButton
            }
        } else if isActiveThisModel {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Active · \(app.engine.backendIsGPU ? "Metal GPU" : "CPU")")
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                }
                .foregroundStyle(Theme.success)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(Theme.success.opacity(0.12))
                )

                Button("Unload") {
                    Task { @MainActor in await app.unloadActiveModel() }
                }
                .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                .frame(width: 86)

                deleteButton
            }
        } else if isLoadingThisModel {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    ProgressView()
                        .scaleEffect(0.65)
                        .tint(Theme.accent)
                    Text("Loading on-device…")
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(Theme.accent.opacity(0.1))
                )
                deleteButton
            }
        } else {
            HStack(spacing: 8) {
                Button {
                    Task { @MainActor in await app.loadSelectedModel() }
                } label: {
                    Label(app.engine.errorMessage == nil ? "Load model" : "Try loading again", systemImage: "play.circle.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
                deleteButton
            }
        }
    }

    private var deleteButton: some View {
        Button {
            confirmDelete = true
        } label: {
            Image(systemName: "trash")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.danger)
                .frame(width: 42, height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Theme.danger.opacity(0.1))
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete \(model.name)")
    }
}
