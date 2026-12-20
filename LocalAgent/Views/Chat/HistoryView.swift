import Foundation
import SwiftUI

/// Full-screen previous chats view with a toolbar for quick actions.
struct HistoryView: View {
    @Environment(AppModel.self) private var app

    @State private var dragOffset: CGFloat = 0
    @State private var isSearching = false
    @State private var searchText = ""
    @State private var renameChatID: UUID?
    @State private var renameText = ""
    @State private var showRenameAlert = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if isSearching {
                searchBar
            }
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
            bottomBar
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
        .onChange(of: isSearching) { _, active in
            if active {
                DispatchQueue.main.async {
                    searchFocused = true
                }
            } else {
                searchFocused = false
                searchText = ""
            }
        }
        .onChange(of: app.isChatsOpen) { _, open in
            if !open {
                isSearching = false
                searchText = ""
            }
        }
        .alert("Rename chat", isPresented: $showRenameAlert) {
            TextField("Chat title", text: $renameText)
            Button("Save") {
                if let id = renameChatID {
                    app.renameChat(id, title: renameText)
                }
                renameChatID = nil
            }
            Button("Cancel", role: .cancel) {
                renameChatID = nil
            }
        } message: {
            Text("Enter a new title for this conversation.")
        }
    }

    // MARK: Compact toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("Chats")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(Theme.label)

            Spacer(minLength: 6)

            HStack(spacing: 0) {
                DrawerToolbarButton(
                    systemName: "magnifyingglass",
                    accessibilityLabel: "Search chats"
                ) {
                    isSearching.toggle()
                }

                DrawerToolbarButton(
                    systemName: "xmark",
                    accessibilityLabel: "Close chats"
                ) {
                    app.closeChats()
                }
            }
            .background {
                GlassBackdrop(shape: Capsule(style: .continuous))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(height: 60)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button {
                app.openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.label)
                    .frame(width: 52, height: 52)
                    .background {
                        GlassBackdrop(shape: Circle())
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")

            Spacer(minLength: 4)

            Button {
                app.newChat()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 18, weight: .semibold))
                    Text("Chat")
                        .font(.system(size: 16.5, weight: .semibold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 22)
                .frame(height: 52)
                .background {
                    GlassBackdrop(shape: Capsule(style: .continuous), prominent: true)
                }
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(app.isBusy)
            .opacity(app.isBusy ? 0.45 : 1)
            .accessibilityLabel("New chat")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.tertiaryLabel)

            TextField("Search chats", text: $searchText)
                .font(.system(size: 15))
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.tertiaryLabel)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            GlassBackdrop(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    // MARK: Previous chats

    private var filteredChats: [ChatSession] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return app.chatsSorted }
        return app.chatsSorted.filter { chat in
            chat.displayTitle.localizedCaseInsensitiveContains(query)
                || chat.previewText.localizedCaseInsensitiveContains(query)
                || chat.messages.contains { $0.text.localizedCaseInsensitiveContains(query) }
        }
    }

    private var isFiltering: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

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
        } else if filteredChats.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(Theme.tertiaryLabel)
                Text("No matching chats")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.label)
                Text("Try a different search.")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 20)
        } else {
            List {
                Section {
                    ForEach(filteredChats) { chat in
                        chatRow(chat)
                            .listRowInsets(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12))
                            .listRowBackground(
                                chat.id == app.chatStore.currentChatID
                                    ? Theme.accentSoft.opacity(0.65)
                                    : Color.clear
                            )
                            .contextMenu {
                                chatMenu(chat)
                            }
                    }
                } header: {
                    Text(isFiltering ? "Results" : "Previous chats")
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

    @ViewBuilder private func chatMenu(_ chat: ChatSession) -> some View {
        Button {
            app.togglePin(chat.id)
        } label: {
            Label(chat.isPinned ? "Unpin" : "Pin", systemImage: chat.isPinned ? "pin.slash" : "pin")
        }
        .disabled(app.isBusy)

        Button {
            beginRename(chat)
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        .disabled(app.isBusy)

        Button(role: .destructive) {
            app.deleteChat(chat.id)
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .disabled(app.isBusy)
    }

    private func beginRename(_ chat: ChatSession) {
        renameChatID = chat.id
        renameText = chat.displayTitle
        showRenameAlert = true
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
                    HStack(spacing: 4) {
                        if chat.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        Text(relativeDate(chat.updatedAt))
                            .font(.caption2)
                            .foregroundStyle(Theme.tertiaryLabel)
                    }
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
                .font(.system(size: 18.5, weight: .semibold))
                .foregroundStyle(Theme.label)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityLabel(accessibilityLabel)
    }
}
