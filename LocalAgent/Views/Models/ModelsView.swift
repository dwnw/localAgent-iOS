import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @Environment(AppModel.self) private var app
    @State private var showImporter = false
    @State private var showHuggingFaceImporter = false

    private var litertlmType: UTType {
        UTType(filenameExtension: "litertlm") ?? .data
    }

    var body: some View {
        List {
            activeSection

            Section {
                ForEach(app.allModels) { model in
                    ModelRowView(model: model)
                }
            } header: {
                Text("Models")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Download once, then run offline. Tap a model or its gear to change settings for that model only.")
                    if let url = URL(string: "https://huggingface.co/litert-community") {
                        Link("Browse more models on Hugging Face", destination: url)
                    }
                    Text("Gemma 4, Qwen3 and Ternary Bonsai models are Apache-2.0 licensed. Runtime: LiteRT-LM 0.21.0.")
                }
            }

            Section {
                Button {
                    showHuggingFaceImporter = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "link")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Import from Hugging Face")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Theme.label)
                            Text("Paste a model or .litertlm file link")
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryLabel)
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .disabled(app.modelManager.isImporting || app.isBusy)

                Button {
                    showImporter = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.modelManager.isImporting ? "Importing…" : "Import from Files")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Theme.label)
                            Text("Add a .litertlm model from Files")
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryLabel)
                        }
                        Spacer(minLength: 4)
                        if app.modelManager.isImporting {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .disabled(app.modelManager.isImporting || app.isBusy)
            } header: {
                Text("Import")
            } footer: {
                Text("Paste a Hugging Face model page or direct .litertlm link, or download a .litertlm file to Files and import it here. LocalAgent reads its context length, memory needs, tool support and thinking support automatically.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Models")
        .sheet(isPresented: $showHuggingFaceImporter) {
            HuggingFaceImportSheet()
                .environment(app)
        }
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

    @ViewBuilder private var activeSection: some View {
        switch app.engine.loadState {
        case .loading(let id):
            Section {
                ActiveModelRow(
                    mode: .loading,
                    model: app.allModels.first(where: { $0.id == id }) ?? app.selectedModel,
                    message: nil,
                    fallbackNote: nil
                )
            }
        case .ready(let id):
            Section {
                ActiveModelRow(
                    mode: .ready,
                    model: app.allModels.first(where: { $0.id == id }) ?? app.selectedModel,
                    message: nil,
                    fallbackNote: app.engine.fallbackNote
                )
            }
        case .failed(let message):
            Section {
                ActiveModelRow(
                    mode: .failed,
                    model: app.selectedModel,
                    message: message,
                    fallbackNote: nil
                )
            }
        case .idle:
            EmptyView()
        }
    }
}
