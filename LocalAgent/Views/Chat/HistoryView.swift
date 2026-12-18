import Foundation
import SwiftUI

/// Full-screen menu and chat history, opened from the top-left button in chat.
/// It replaces the old bottom tab bar and the small popup sheet.
struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        app.newChat()
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 24)
                            Text("New chat")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                            Spacer(minLength: 4)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(app.isBusy)
                    .opacity(app.isBusy ? 0.4 : 1)
                }

                Section {
                    Button {
                        app.openModels()
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "square.stack.3d.up")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Theme.secondaryLabel)
                                .frame(width: 24)
                            Text("Models")
                                .font(.system(size: 16))
                                .foregroundStyle(Theme.label)
                            Spacer(minLength: 4)
                            Text(app.selectedModel.shortName)
                                .font(.footnote)
                                .foregroundStyle(Theme.secondaryLabel)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.tertiaryLabel)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        app.openSettings()
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Theme.secondaryLabel)
                                .frame(width: 24)
                            Text("Settings")
                                .font(.system(size: 16))
                                .foregroundStyle(Theme.label)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.tertiaryLabel)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Section {
                    if app.chatsSorted.isEmpty {
                        Text("No previous chats yet. Conversations you start will appear here.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryLabel)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(app.chatsSorted) { chat in
                            Button {
                                app.selectChat(chat.id)
                                dismiss()
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(chat.displayTitle)
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(Theme.label)
                                            .lineLimit(1)
                                        Text(chat.previewText)
                                            .font(.subheadline)
                                            .foregroundStyle(Theme.secondaryLabel)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: 8)
                                    VStack(alignment: .trailing, spacing: 5) {
                                        Text(relativeDate(chat.updatedAt))
                                            .font(.caption)
                                            .foregroundStyle(Theme.tertiaryLabel)
                                        if chat.id == app.chatStore.currentChatID {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(Theme.accent)
                                        }
                                    }
                                }
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(app.isBusy)
                            .opacity(app.isBusy ? 0.5 : 1)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    app.deleteChat(chat.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .disabled(app.isBusy)
                            }
                        }
                    }
                } header: {
                    Text("Chats")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if app.isBusy {
                    Text("Stop the current response to start a new chat, switch chats or change models.")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryLabel)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(Theme.secondaryBackground)
                }
            }
        }
    }

    private func relativeDate(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "Now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        if seconds < 604_800 { return "\(Int(seconds / 86_400))d" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
