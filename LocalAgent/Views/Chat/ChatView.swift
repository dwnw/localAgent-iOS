import Foundation
import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var app
    @State private var composerText = ""
    @State private var showChats = false
    @FocusState private var composerFocused: Bool

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Rectangle()
                    .fill(Theme.border.opacity(0.65))
                    .frame(height: 0.5)
                content
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ChatComposerBar(text: $composerText, isFocused: $composerFocused) { prompt in
                submit(prompt)
            }
        }
        .sheet(isPresented: $showChats) {
            ChatsSheet()
                .environment(app)
        }
    }

    // MARK: Header

    private var statusColor: Color {
        let model = app.selectedModel
        switch app.engine.loadState {
        case .ready(let id) where id == model.id:
            return Theme.success
        case .loading(let id) where id == model.id:
            return Theme.warning
        case .failed:
            return Theme.danger
        default:
            return app.modelManager.isDownloaded(model) ? Theme.accent : Theme.textTertiary
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                showChats = true
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(IconButtonStyle(size: 38))
            .accessibilityLabel("Chats")

            Spacer(minLength: 2)

            Button {
                app.selectedTab = .models
            } label: {
                VStack(spacing: 2) {
                    HStack(spacing: 6) {
                        AgentAvatar(size: 22)
                        Text("LocalAgent")
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.textPrimary)
                    }
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                        Text(app.headerStatus)
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Current model: \(app.headerStatus). Opens Models.")

            Spacer(minLength: 2)

            Button {
                app.newChat()
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(IconButtonStyle(size: 38))
            .disabled(app.isBusy)
            .opacity(app.isBusy ? 0.4 : 1)
            .accessibilityLabel("New chat")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    // MARK: Conversation body

    @ViewBuilder private var content: some View {
        if let chat = app.currentChat, !chat.messages.isEmpty {
            messageScroll(chat: chat)
        } else {
            EmptyStateView { prompt in
                submit(prompt)
            }
        }
    }

    private func messageScroll(chat: ChatSession) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(chat.messages) { message in
                        MessageRow(message: message)
                            .id(message.id)
                    }
                    if app.isCompacting {
                        CompactionProgressCard(status: app.compactionStatus ?? "Writing memory…")
                            .id("compaction-progress")
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom-anchor")
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: app.scrollTick) { _, _ in
                withAnimation(.easeOut(duration: 0.16)) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: app.chatStore.currentChatID) { _, _ in
                if let lastID = app.currentChat?.messages.last?.id {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
            .onAppear {
                if let lastID = chat.messages.last?.id {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
        }
    }

    private func submit(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if app.sendMessage(trimmed) {
            composerText = ""
            composerFocused = false
        }
    }
}

// MARK: - Composer

struct ChatComposerBar: View {
    @Environment(AppModel.self) private var app
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    var onSubmit: (String) -> Void

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var primaryDisabled: Bool {
        if app.isStopping { return true }
        if app.isBusy { return false }
        return trimmedText.isEmpty
    }

    private var progressColor: Color {
        if app.contextFraction >= 0.85 { return Theme.warning }
        if app.contextFraction >= 0.6 { return Theme.accentTertiary }
        return Theme.accent
    }

    var body: some View {
        VStack(spacing: 8) {
            if app.isCompacting {
                compactingRow
            } else {
                contextRow
            }

            HStack(alignment: .bottom, spacing: 10) {
                HStack(alignment: .bottom, spacing: 8) {
                    Image(systemName: app.settings.agentModeEnabled ? "globe.americas.fill" : "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.bottom, 12)

                    TextField("Message LocalAgent…", text: $text, axis: .vertical)
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1...6)
                        .focused(isFocused)
                        .submitLabel(.send)
                        .onSubmit {
                            if !app.isBusy { onSubmit(text) }
                        }
                        .padding(.vertical, 11)
                        .disabled(app.isCompacting)
                }
                .padding(.horizontal, 14)
                .background(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Theme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(isFocused.wrappedValue ? Theme.accent.opacity(0.6) : Theme.border, lineWidth: isFocused.wrappedValue ? 1.5 : 1)
                )
                .shadow(color: Color.black.opacity(0.06), radius: 12, x: 0, y: 4)

                Button(action: primaryAction) {
                    ZStack {
                        if app.isBusy {
                            Circle().fill(Theme.danger)
                        } else {
                            Circle().fill(Theme.accentGradient)
                        }
                        if app.isStopping {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: app.isBusy ? "stop.fill" : "arrow.up")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 46, height: 46)
                    .shadow(color: (app.isBusy ? Theme.danger : Theme.accent).opacity(0.3), radius: 8, x: 0, y: 4)
                }
                .disabled(primaryDisabled)
                .opacity(primaryDisabled ? 0.45 : 1)
                .accessibilityLabel(app.isBusy ? "Stop" : "Send message")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.border.opacity(0.65))
                .frame(height: 0.5)
        }
    }

    private var contextRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "memorychip")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
            Text("Context \(ModelFormat.tokens(app.currentContextTokens)) / \(ModelFormat.context(app.contextLimit))")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.textSecondary)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.surfaceStrong)
                    Capsule()
                        .fill(progressColor)
                        .frame(width: max(3, geometry.size.width * CGFloat(app.contextFraction)))
                }
            }
            .frame(width: 52, height: 5)

            Spacer(minLength: 2)

            if app.currentContextTokens > 0 && app.contextFraction >= 0.45 {
                Button {
                    app.compactCurrentChat()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10, weight: .bold))
                        Text("Compact")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(Theme.accent)
                }
                .disabled(app.isBusy)
                .accessibilityLabel("Compact conversation into memory")
            }

            if app.settings.agentModeEnabled {
                HStack(spacing: 3) {
                    Image(systemName: "globe.americas.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Web agent")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(Theme.accentSecondary)
            } else {
                Text("Chat only")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 16)
    }

    private var compactingRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .scaleEffect(0.6)
                .frame(width: 14, height: 14)
                .tint(Theme.accent)
            Text(app.compactionStatus ?? "Compacting conversation…")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            Text("Tap stop to cancel")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 4)
        .frame(height: 16)
    }

    private func primaryAction() {
        if app.isBusy {
            app.stopCurrentWork()
        } else {
            onSubmit(text)
        }
    }
}
