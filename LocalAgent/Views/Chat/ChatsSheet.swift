import Foundation
import SwiftUI

struct ChatsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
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
            .listStyle(.insetGrouped)
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        app.newChat()
                        dismiss()
                    } label: {
                        Label("New chat", systemImage: "square.and.pencil")
                    }
                    .disabled(app.isBusy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if app.isBusy {
                    Text("Stop the current response to switch chats.")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryLabel)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(Theme.secondaryBackground)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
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
