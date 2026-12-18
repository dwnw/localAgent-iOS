import Foundation
import SwiftUI

struct SuggestionItem: Identifiable {
    let id: String
    let icon: String
    let title: String
    let prompt: String
    let color: Color
}

struct EmptyStateView: View {
    @Environment(AppModel.self) private var app
    var onSuggestion: (String) -> Void

    private static let suggestions: [SuggestionItem] = [
        SuggestionItem(
            id: "news",
            icon: "globe.americas.fill",
            title: "Research live",
            prompt: "What are the biggest AI announcements this week? Search the web and cite your sources.",
            color: Color(hex: 0x3F6CF5)
        ),
        SuggestionItem(
            id: "compare",
            icon: "scale.3d",
            title: "Compare options",
            prompt: "Compare the latest iPhone Pro and Galaxy Ultra cameras using recent reviews. Give me a short verdict with sources.",
            color: Color(hex: 0x1FA9BA)
        ),
        SuggestionItem(
            id: "plan",
            icon: "map.fill",
            title: "Plan a trip",
            prompt: "Plan a three-day trip to Kyoto for someone who loves food and walking. Check current opening hours and seasonal tips.",
            color: Color(hex: 0x9B51E0)
        ),
        SuggestionItem(
            id: "explain",
            icon: "lightbulb.fill",
            title: "Explain something",
            prompt: "Explain how an on-device language model fits inside an iPhone's memory, in simple terms.",
            color: Color(hex: 0xE07A2F)
        )
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                AgentOrbView()
                    .padding(.top, 14)

                VStack(spacing: 8) {
                    Text("Private intelligence,\nright on your iPhone.")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Theme.textPrimary)
                        .lineSpacing(2)
                    Text("Chat, research the live web, and get sourced answers — all on-device. No account. No cloud.")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .padding(.horizontal, 8)
                }

                statusCard

                VStack(alignment: .leading, spacing: 10) {
                    Text("Try an agent task")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .tracking(0.7)
                        .foregroundStyle(Theme.textTertiary)
                        .textCase(.uppercase)
                        .padding(.leading, 4)

                    ForEach(Self.suggestions) { suggestion in
                        Button {
                            onSuggestion(suggestion.prompt)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(suggestion.color.opacity(0.14))
                                    Image(systemName: suggestion.icon)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(suggestion.color)
                                }
                                .frame(width: 40, height: 40)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(suggestion.title)
                                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                                        .foregroundStyle(Theme.textPrimary)
                                    Text(suggestion.prompt)
                                        .font(.system(size: 13))
                                        .foregroundStyle(Theme.textSecondary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .cardStyle(cornerRadius: 18)
                        }
                        .buttonStyle(.plain)
                        .disabled(app.isBusy)
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.success)
                    Text("Inference never leaves your iPhone. Only search queries and page requests do.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: Model status card

    @ViewBuilder private var statusCard: some View {
        let model = app.selectedModel
        switch app.engine.loadState {
        case .loading(let id) where id == model.id:
            HStack(spacing: 12) {
                ProgressView().tint(Theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Warming up \(model.name)…")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Loading weights into memory on \(app.selectedBackendLabel). This can take a few seconds.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle(cornerRadius: 18)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(model.name) couldn't load")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.textPrimary)
                        Text(message)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 10) {
                    Button("Try again") {
                        Task { await app.loadSelectedModel() }
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.accent))
                    Button("Models") {
                        app.selectedTab = .models
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle(cornerRadius: 18)

        default:
            if app.modelManager.isDownloaded(model) {
                if app.isSelectedModelReady {
                    EmptyView()
                } else {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Theme.accent.opacity(0.13))
                            Image(systemName: "cpu.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        .frame(width: 42, height: 42)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(model.name) is downloaded")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .foregroundStyle(Theme.textPrimary)
                            Text("Load it on-device to start chatting. \(ModelFormat.context(model.maxContextTokens)) max context · \(model.sizeLabel).")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer(minLength: 4)
                        Button("Load") {
                            Task { await app.loadSelectedModel() }
                        }
                        .buttonStyle(SoftButtonStyle(tint: Theme.accent))
                        .frame(width: 82)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cardStyle(cornerRadius: 18)
                }
            } else {
                notInstalledCard(model: model)
            }
        }
    }

    @ViewBuilder private func notInstalledCard(model: LocalModel) -> some View {
        let compatibility = DeviceCapabilities.compatibility(for: model)
        let progress = app.modelManager.progress[model.id]
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.accentGradient)
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text("No model installed yet")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Start with \(model.name) (\(model.sizeLabel)) or choose a smaller model. Download once, then run offline.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let progress, compatibility.isSupported {
                downloadProgressView(progress, model: model)
            } else if compatibility.isSupported {
                HStack(spacing: 10) {
                    Button {
                        app.modelManager.startDownload(model)
                    } label: {
                        Label("Download \(model.sizeLabel)", systemImage: "arrow.down")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    Button("Browse models") {
                        app.selectedTab = .models
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.accent))
                    .frame(width: 128)
                }
                if !compatibility.isIdeal {
                    Text(compatibility.message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.warning)
                }
            } else {
                Text(compatibility.message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.warning)
                Button("Browse smaller models") {
                    app.selectedTab = .models
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 18, highlighted: true)
    }

    @ViewBuilder private func downloadProgressView(_ progress: DownloadProgress, model: LocalModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch progress.phase {
            case .downloading:
                ProgressView(value: progress.fraction)
                    .tint(Theme.accent)
                HStack {
                    Text("Downloading \(Int(progress.fraction * 100))% · \(ModelFormat.bytes(progress.bytesDownloaded)) of \(ModelFormat.bytes(progress.totalBytes))")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button("Pause") { app.modelManager.pauseDownload(model) }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
            case .paused(let reason):
                if let reason {
                    Text(reason).font(.system(size: 12)).foregroundStyle(Theme.warning)
                }
                HStack(spacing: 10) {
                    Button("Resume download") { app.modelManager.resumeDownload(model) }
                        .buttonStyle(PrimaryButtonStyle())
                    Button("Models") { app.selectedTab = .models }
                        .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                        .frame(width: 96)
                }
            case .failed(let message):
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Retry download") { app.modelManager.startDownload(model) }
                        .buttonStyle(PrimaryButtonStyle())
                    Button("Models") { app.selectedTab = .models }
                        .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                        .frame(width: 96)
                }
            }
        }
    }
}
