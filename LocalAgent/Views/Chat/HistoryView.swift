import Foundation
import SwiftUI

/// A compact left-side slide-over with a toolbar for quick actions and the
/// list of previous chats. It leaves the chat visible on the right instead of
/// taking over the whole screen.
struct HistoryView: View {
    @Environment(AppModel.self) private var app

    @State private var dragOffset: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle()
                .fill(Theme.separator.opacity(0.45))
                .frame(height: 0.5)
            previousChats
            if app.isBusy {
                Text("Stop the current response to start a new chat, switch chats or change models.")
                    .font(.caption2)
                    .foregroundStyle(Theme.secondaryLabel)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(Theme.secondaryBackground)
            }
        }
        .background(Theme.background)
        .offset(x: min(0, dragOffset))
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    dragOffset = min(0, value.translation.width)
                }
                .onEnded { value in
                    let horizontal = abs(value.translation.width) > abs(value.translation.height)
                    if horizontal && (value.translation.width < -70 || value.predictedEndTranslation.width < -140) {
                        app.closeChats()
                    }
                    withAnimation(.easeOut(duration: 0.18)) {
                        dragOffset = 0
                    }
                }
        )
    }

    // MARK: Compact toolbar

    private var toolbar: some View {
        HStack(spacing: 2) {
            Text("Chats")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.label)

            Spacer(minLength: 6)

            DrawerToolbarButton(
                systemName: "square.and.pencil",
                accessibilityLabel: "New chat",
                isEnabled: !app.isBusy
            ) {
                app.newChat()
            }

            DrawerToolbarButton(
                systemName: "square.stack.3d.up",
                accessibilityLabel: "Models"
            ) {
                app.openModels()
            }

            DrawerToolbarButton(
                systemName: "gearshape",
                accessibilityLabel: "Settings"
            ) {
                app.openSettings()
            }

            DrawerToolbarButton(
                systemName: "xmark",
                accessibilityLabel: "Close chats"
            ) {
                app.closeChats()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    // MARK: Previous chats

    @ViewBuilder private var previousChats: some View {
        if app.chatsSorted.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(Theme.tertiaryLabel)
                Text("No previous chats yet")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.label)
                Text("Conversations you start will appear here.")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 20)
        } else {
            List {
                Section {
                    ForEach(app.chatsSorted) { chat in
                        chatRow(chat)
                            .listRowInsets(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12))
                            .listRowBackground(
                                chat.id == app.chatStore.currentChatID
                                    ? Theme.accentSoft.opacity(0.65)
                                    : Color.clear
                            )
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    app.deleteChat(chat.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .disabled(app.isBusy)
                            }
                    }
                } header: {
                    Text("Previous chats")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.tertiaryLabel)
                        .textCase(nil)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
        }
    }

    private func chatRow(_ chat: ChatSession) -> some View {
        Button {
            app.selectChat(chat.id)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(chat.displayTitle)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                    Text(chat.previewText)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryLabel)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 5) {
                    Text(relativeDate(chat.updatedAt))
                        .font(.caption2)
                        .foregroundStyle(Theme.tertiaryLabel)
                    if chat.id == app.chatStore.currentChatID {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(app.isBusy)
        .opacity(app.isBusy ? 0.5 : 1)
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

private struct DrawerToolbarButton: View {
    let systemName: String
    let accessibilityLabel: String
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.label)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.3)
        .accessibilityLabel(accessibilityLabel)
    }
}
