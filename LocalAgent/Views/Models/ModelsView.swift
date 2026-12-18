import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @Environment(AppModel.self) private var app
    @State private var showImporter = false

    private var litertlmType: UTType {
        UTType(filenameExtension: "litertlm") ?? .data
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        introCard
                        activeSection
                        libraryHeader
                        ForEach(app.allModels) { model in
                            ModelCardView(model: model)
                        }
                        importCard
                        footerNote
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 36)
                }
            }
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.large)
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [litertlmType],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        Task { @MainActor in await app.importModel(from: url) }
                    }
                case .failure(let error):
                    app.alert = AppAlert(title: "Import failed", message: error.localizedDescription)
                }
            }
        }
    }

    // MARK: Hero

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PRIVATE MODELS")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .tracking(1.4)
                        .foregroundStyle(Color.white.opacity(0.68))
                    Text("Big-brain models,\nentirely on your device.")
                        .font(.system(size: 25, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineSpacing(1)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.13))
                    Circle()
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    Image(systemName: "cpu.fill")
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 58, height: 58)
            }

            Text("Download once and run with Google's LiteRT-LM runtime. Gemma 4 and Qwen3 bring web tools, thinking mode and up to 128K context on GPU editions — with no cloud inference.")
                .font(.system(size: 13.5))
                .foregroundStyle(Color.white.opacity(0.82))
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                IntroStat(title: "Device RAM", value: DeviceCapabilities.physicalMemoryLabel, icon: "memorychip")
                IntroStat(title: "Selected max", value: "\(ModelFormat.context(app.selectedModel.maxContextTokens)) ctx", icon: "square.stack.3d.up.fill")
                IntroStat(title: "Compute", value: DeviceCapabilities.isSimulator ? "CPU" : (app.settings.backendPreference == .cpu ? "CPU" : "Metal GPU"), icon: "bolt.fill")
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Theme.heroGradient)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: Color(hex: 0x2B2FA8).opacity(0.26), radius: 18, x: 0, y: 10)
    }

    // MARK: Active model

    @ViewBuilder private var activeSection: some View {
        switch app.engine.loadState {
        case .loading(let id):
            ActiveModelBanner(
                mode: .loading,
                model: app.allModels.first(where: { $0.id == id }) ?? app.selectedModel,
                backend: app.selectedBackendLabel,
                message: nil,
                fallbackNote: nil
            )
        case .ready(let id):
            ActiveModelBanner(
                mode: .ready,
                model: app.allModels.first(where: { $0.id == id }) ?? app.selectedModel,
                backend: app.selectedBackendLabel,
                message: "\(ModelFormat.context(app.engine.contextLimit)) context · uses \(ModelFormat.tokens(app.currentContextTokens)) tokens in this chat",
                fallbackNote: app.engine.fallbackNote
            )
        case .failed(let message):
            ActiveModelBanner(
                mode: .failed,
                model: app.selectedModel,
                backend: app.selectedBackendLabel,
                message: message,
                fallbackNote: nil
            )
        case .idle:
            EmptyView()
        }
    }

    // MARK: Library

    private var libraryHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Model library")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            if !app.modelManager.importedModels.isEmpty {
                Text("\(app.modelManager.downloadedModels.count) installed · \(app.modelManager.importedModels.count) imported")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            } else {
                Text("\(app.modelManager.downloadedModels.count) installed")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
    }

    private var importCard: some View {
        Button {
            showImporter = true
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.surfaceAlt)
                    Image(systemName: app.modelManager.isImporting ? "hourglass" : "square.and.arrow.down")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 3) {
                    Text(app.modelManager.isImporting ? "Importing model…" : "Import a .litertlm model")
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Add another LiteRT-LM bundle from Files. LocalAgent reads its context and capabilities automatically.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if app.modelManager.isImporting {
                    ProgressView().tint(Theme.accent)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Theme.surface.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Theme.border, style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
            )
        }
        .buttonStyle(.plain)
        .disabled(app.modelManager.isImporting || app.isBusy)
        .padding(.top, 2)
    }

    private var footerNote: some View {
        VStack(spacing: 5) {
            Text("Models download from Hugging Face on first use, then run offline.")
            Text("Gemma 4 and Qwen3 are Apache-2.0 licensed. Runtime: LiteRT-LM 0.21.0.")
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.textTertiary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }
}

struct IntroStat: View {
    let title: String
    let value: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
                Text(title.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.4)
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.6))
            Text(value)
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.white.opacity(0.1))
        )
    }
}
