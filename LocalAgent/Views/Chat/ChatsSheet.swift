import Foundation
import SwiftUI

struct ChatsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    LazyVStack(spacing: 10) {
                        Button {
                            app.newChat()
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    Circle().fill(Theme.accentGradient)
                                    Image(systemName: "plus")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                                .frame(width: 34, height: 34)
                                Text("New chat")
                                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Theme.textPrimary)
                                Spacer()
                                if app.isSelectedModelReady {
                                    Text(app.selectedModel.shortName)
                                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                        .foregroundStyle(Theme.textSecondary)
                                }
                            }
                            .padding(13)
                            .cardStyle(cornerRadius: 18, highlighted: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(app.isBusy)
                        .opacity(app.isBusy ? 0.5 : 1)

                        if app.isBusy {
                            Text("Stop the current response to switch or delete chats.")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textTertiary)
                                .padding(.top, 2)
                        }

                        ForEach(app.chatsSorted) { chat in
                            ChatListRow(chat: chat, isCurrent: chat.id == app.chatStore.currentChatID)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    app.selectChat(chat.id)
                                    dismiss()
                                }
                                .contextMenu {
                                    Button(role: .destructive) {
                                        app.deleteChat(chat.id)
                                    } label: {
                                        Label("Delete chat", systemImage: "trash")
                                    }
                                    .disabled(app.isBusy)
                                }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct ChatListRow: View {
    let chat: ChatSession
    let isCurrent: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isCurrent ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.surfaceAlt))
                Image(systemName: chat.memorySummary == nil ? "bubble.left.fill" : "brain.head.profile")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isCurrent ? Color.white : Theme.textSecondary)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(chat.displayTitle)
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(DateDisplay.relative(chat.updatedAt))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
                Text(chat.previewText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 8) {
                    if chat.messages.contains(where: { $0.role == .user || $0.role == .assistant }) {
                        Label("\(chat.messages.filter { $0.role == .user || $0.role == .assistant }.count) messages", systemImage: "text.bubble")
                    }
                    if chat.contextTokens > 0 {
                        Label("\(ModelFormat.tokens(chat.contextTokens)) tokens", systemImage: "memorychip")
                    }
                    if chat.memorySummary != nil {
                        Label("Memory", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 1)
            }

            if isCurrent {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.top, 2)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 18, highlighted: isCurrent)
    }
}
