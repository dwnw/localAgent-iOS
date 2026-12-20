import Foundation
import SwiftUI

/// A compact, native model switcher opened from the chat title. Shows installed
/// models, marks the active one, and links to the Models tab for downloads.
struct ModelPickerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    private var installedModels: [LocalModel] {
        app.allModels.filter { app.modelManager.isDownloaded($0) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if installedModels.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "square.stack.3d.up")
                                .font(.system(size: 26, weight: .regular))
                                .foregroundStyle(Theme.tertiaryLabel)
                            Text("No models installed")
                                .font(.headline)
                                .foregroundStyle(Theme.label)
                            Text("Download a local model to start chatting.")
                                .font(.subheadline)
                                .foregroundStyle(Theme.secondaryLabel)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(installedModels) { model in
                            Button {
                                select(model)
                            } label: {
                                HStack(spacing: 12) {
                                    ModelIcon(family: model.family, size: 34)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(model.name)
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(Theme.label)
                                            .lineLimit(1)
                                        Text(subtitle(for: model))
                                            .font(.caption)
                                            .foregroundStyle(Theme.secondaryLabel)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 6)
                                    if app.settings.selectedModelID == model.id {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(app.isBusy)
                        }
                    }
                } header: {
                    Text("On this device")
                } footer: {
                    if app.isBusy {
                        Text("Stop the current response to switch models.")
                    } else {
                        Text("Models run entirely on this device.")
                    }
                }

                Section {
                    Button {
                        app.openModels()
                        dismiss()
                    } label: {
                        Label(installedModels.isEmpty ? "Browse models" : "Manage models", systemImage: "square.stack.3d.up")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Choose model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func select(_ model: LocalModel) {
        if app.settings.selectedModelID != model.id {
            app.selectModel(model)
        }
        dismiss()
    }

    private func subtitle(for model: LocalModel) -> String {
        var parts = [model.sizeLabel, "\(model.contextLabel) context"]
        if model.isGPUOnly { parts.append("GPU only") }
        if model.isExperimental { parts.append("Experimental") }
        if app.engine.readyModelID == model.id {
            parts.append("Active")
        } else if app.engine.loadState == .loading(model.id) {
            parts.append("Loading…")
        }
        return parts.joined(separator: " · ")
    }
}
