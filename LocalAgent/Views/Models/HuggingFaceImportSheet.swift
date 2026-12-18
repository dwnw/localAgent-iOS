import Foundation
import SwiftUI

/// Paste a public Hugging Face model page or direct `.litertlm` file link.
/// Repository links with several bundles let the user choose which file to import.
struct HuggingFaceImportSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var link = ""
    @State private var isResolving = false
    @State private var isStarting = false
    @State private var errorMessage: String?
    @State private var resolved: HuggingFaceResolvedLink?
    @FocusState private var linkFocused: Bool

    private var trimmedLink: String {
        link.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://huggingface.co/…", text: $link)
                        .font(.system(size: 15))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .focused($linkFocused)
                        .onSubmit {
                            guard canResolve else { return }
                            Task { @MainActor in await resolve() }
                        }
                        .onChange(of: link) { _, _ in
                            resolved = nil
                            errorMessage = nil
                        }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(Theme.red)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        Task { @MainActor in await resolve() }
                    } label: {
                        HStack(spacing: 8) {
                            Text(isResolving ? "Looking up model…" : "Continue")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Theme.accent)
                            Spacer(minLength: 4)
                            if isResolving {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canResolve)
                    .opacity(canResolve ? 1 : 0.45)
                } header: {
                    Text("Hugging Face link")
                } footer: {
                    Text("Paste a public model page link like huggingface.co/litert-community/Qwen3-0.6B or a direct link to a .litertlm file. LocalAgent finds the LiteRT-LM bundle automatically.")
                }

                if let resolved {
                    Section {
                        ForEach(resolved.files) { file in
                            Button {
                                Task { @MainActor in await start(resolved: resolved, file: file) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "shippingbox")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(Theme.accent)
                                        .frame(width: 28, height: 28)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(Theme.accent.opacity(0.12))
                                        )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(file.displayName)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Theme.label)
                                            .lineLimit(1)
                                        Text(file.fileName)
                                            .font(.caption)
                                            .foregroundStyle(Theme.secondaryLabel)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 6)
                                    if isStarting {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Text(file.sizeLabel)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(Theme.secondaryLabel)
                                        Image(systemName: "arrow.down.circle")
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isStarting || app.isBusy)
                            .opacity(app.isBusy ? 0.45 : 1)
                        }
                    } header: {
                        Text(resolved.files.count == 1 ? "Model file" : "Choose a model file")
                    } footer: {
                        Text("The download continues in the Models list, where you can pause or cancel it. Downloaded models stay on this device and are excluded from backups.")
                    }
                }
            }
            .navigationTitle("Import from Hugging Face")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isStarting)
                }
            }
            .onAppear {
                linkFocused = true
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var canResolve: Bool {
        !trimmedLink.isEmpty && !isResolving && !isStarting && !app.isBusy
    }

    @MainActor
    private func resolve() async {
        guard canResolve else { return }
        linkFocused = false
        isResolving = true
        errorMessage = nil
        resolved = nil
        do {
            let result = try await app.resolveHuggingFaceLink(trimmedLink)
            resolved = result
            isResolving = false
            if result.files.count == 1 {
                await start(resolved: result, file: result.files[0])
            }
        } catch {
            isResolving = false
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func start(resolved result: HuggingFaceResolvedLink, file: HuggingFaceModelFile) async {
        guard !isStarting, !app.isBusy else { return }
        isStarting = true
        errorMessage = nil
        do {
            _ = try app.beginHuggingFaceImport(resolved: result, file: file)
            isStarting = false
            dismiss()
        } catch {
            isStarting = false
            errorMessage = error.localizedDescription
        }
    }
}
