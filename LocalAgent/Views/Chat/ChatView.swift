import Foundation
import SwiftUI
import UIKit

private struct ChatViewportWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Owns auto-follow and direct UIScrollView scrolling. Scrolling the underlying
/// scroll view only when its content size grows avoids the per-token
/// `ScrollViewReader` churn that made scrolling feel frozen and swallowed taps.
final class ChatScrollController {
    weak var scrollView: UIScrollView?
    var onNearBottomChange: ((Bool) -> Void)?
    private(set) var isNearBottom = true
    private(set) var isUserInteracting = false
    private(set) var autoFollow = true
    private var autoFollowPaused = false
    private var lastContentSize: CGSize = .zero
    private var lastBoundsSize: CGSize = .zero

    func attach(_ scrollView: UIScrollView) {
        self.scrollView = scrollView
        lastContentSize = scrollView.contentSize
        lastBoundsSize = scrollView.bounds.size
        if autoFollow {
            scrollToBottom(animated: false, force: true)
        }
    }

    func detach(_ scrollView: UIScrollView) {
        if self.scrollView === scrollView {
            self.scrollView = nil
        }
    }

    func startFollowing(animated: Bool = false) {
        isUserInteracting = false
        autoFollow = true
        autoFollowPaused = false
        setNearBottom(true)
        scrollToBottom(animated: animated, force: true)
    }

    /// Stops auto-follow when the user expands or collapses a section. Without
    /// this, layout growth would yank the transcript to the bottom and fight
    /// the user's scroll gesture.
    func pauseAutoFollow() {
        autoFollow = false
        autoFollowPaused = true
    }

    func scrollToBottomIfFollowing() {
        guard autoFollow, !isUserInteracting else { return }
        scrollToBottom(animated: false, force: false)
    }

    private func scrollToBottom(animated: Bool, force: Bool) {
        guard let scrollView else { return }
        let insetTop = scrollView.adjustedContentInset.top
        let insetBottom = scrollView.adjustedContentInset.bottom
        let targetY = max(
            -insetTop,
            scrollView.contentSize.height - scrollView.bounds.height + insetBottom
        )
        guard force || abs(scrollView.contentOffset.y - targetY) > 1 else { return }
        scrollView.setContentOffset(
            CGPoint(x: scrollView.contentOffset.x, y: targetY),
            animated: animated
        )
    }

    func userInteractionChanged(_ active: Bool) {
        isUserInteracting = active
        if active {
            autoFollow = false
            autoFollowPaused = false
        } else if isNearBottom {
            autoFollow = true
            autoFollowPaused = false
            scrollToBottom(animated: false, force: false)
        }
    }

    func updateNearBottom(_ near: Bool) {
        setNearBottom(near)
        if near, !isUserInteracting, !autoFollowPaused {
            autoFollow = true
        } else if !near, isUserInteracting {
            autoFollow = false
        }
    }

    private func setNearBottom(_ near: Bool) {
        guard isNearBottom != near else { return }
        isNearBottom = near
        onNearBottomChange?(near)
    }

    func contentGeometryChanged() {
        guard let scrollView else { return }
        let contentChanged = scrollView.contentSize != lastContentSize
        let boundsChanged = scrollView.bounds.size != lastBoundsSize
        lastContentSize = scrollView.contentSize
        lastBoundsSize = scrollView.bounds.size
        guard autoFollow, !isUserInteracting, contentChanged || boundsChanged else { return }
        let insetTop = scrollView.adjustedContentInset.top
        let insetBottom = scrollView.adjustedContentInset.bottom
        let targetY = max(
            -insetTop,
            scrollView.contentSize.height - scrollView.bounds.height + insetBottom
        )
        if abs(scrollView.contentOffset.y - targetY) > 1 {
            scrollView.setContentOffset(
                CGPoint(x: scrollView.contentOffset.x, y: targetY),
                animated: false
            )
        }
    }
}

/// Observes the underlying `UIScrollView` pan gesture and scroll geometry so
/// streaming auto-follow stops immediately when the user drags (including
/// during deceleration) and resumes only when they return to the bottom.
private struct ScrollInteractionObserver: UIViewRepresentable {
    let controller: ChatScrollController
    var onNearBottomChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        controller.onNearBottomChange = onNearBottomChange
        context.coordinator.attach(from: view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        controller.onNearBottomChange = onNearBottomChange
        context.coordinator.controller = controller
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject {
        var controller: ChatScrollController
        private weak var scrollView: UIScrollView?
        private var observations: [NSKeyValueObservation] = []
        private var attempts = 0
        private var isWaitingForDeceleration = false
        private var checkScheduled = false

        init(controller: ChatScrollController) {
            self.controller = controller
        }

        func attach(from view: UIView) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                if let found = self.locateScrollView(from: view) {
                    self.observe(found)
                    return
                }
                self.attempts += 1
                if self.attempts < 16 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self, weak view] in
                        guard let self, let view else { return }
                        self.attach(from: view)
                    }
                }
            }
        }

        private func locateScrollView(from view: UIView) -> UIScrollView? {
            var ancestor: UIView? = view.superview
            while let current = ancestor {
                if let scrollView = current as? UIScrollView {
                    return scrollView
                }
                if let nested = findScrollView(in: current, excluding: view, depth: 0) {
                    return nested
                }
                ancestor = current.superview
            }
            return nil
        }

        private func findScrollView(in root: UIView, excluding view: UIView, depth: Int) -> UIScrollView? {
            guard depth < 6 else { return nil }
            for subview in root.subviews where subview !== view {
                if let scrollView = subview as? UIScrollView, scrollView.bounds.height > 80 {
                    return scrollView
                }
                if let found = findScrollView(in: subview, excluding: view, depth: depth + 1) {
                    return found
                }
            }
            return nil
        }

        func detach() {
            scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(handlePan(_:)))
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            if let scrollView {
                controller.detach(scrollView)
            }
            scrollView = nil
        }

        private func observe(_ scrollView: UIScrollView) {
            self.scrollView = scrollView
            controller.attach(scrollView)
            scrollView.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
            let offset = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                self?.scheduleScrollCheck()
            }
            let size = scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                self?.scheduleScrollCheck()
            }
            let bounds = scrollView.observe(\.bounds, options: [.new]) { [weak self] _, _ in
                self?.scheduleScrollCheck()
            }
            observations = [offset, size, bounds]
            scheduleScrollCheck()
        }

        private func scheduleScrollCheck() {
            guard !checkScheduled else { return }
            checkScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.checkScheduled = false
                self.checkScrollState()
            }
        }

        private func checkScrollState() {
            guard let scrollView else { return }
            let interacting = scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
            if interacting != controller.isUserInteracting {
                controller.userInteractionChanged(interacting)
            }
            if interacting {
                pollDeceleration()
            }
            controller.contentGeometryChanged()
            let visibleBottom = scrollView.contentOffset.y
                + scrollView.bounds.height
                - scrollView.adjustedContentInset.bottom
            let distance = scrollView.contentSize.height - visibleBottom
            controller.updateNearBottom(distance <= 110)
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                if !controller.isUserInteracting {
                    controller.userInteractionChanged(true)
                }
                pollDeceleration()
                scheduleScrollCheck()
            case .ended, .cancelled, .failed:
                pollDeceleration()
                scheduleScrollCheck()
            default:
                break
            }
        }

        private func pollDeceleration() {
            if isWaitingForDeceleration { return }
            isWaitingForDeceleration = true
            scheduleDecelerationCheck()
        }

        private func scheduleDecelerationCheck() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self else { return }
                guard let scrollView = self.scrollView else {
                    self.isWaitingForDeceleration = false
                    self.controller.userInteractionChanged(false)
                    return
                }
                if scrollView.isDragging || scrollView.isDecelerating || scrollView.isTracking {
                    self.scheduleDecelerationCheck()
                } else {
                    self.isWaitingForDeceleration = false
                    self.controller.userInteractionChanged(false)
                    self.checkScrollState()
                }
            }
        }
    }
}

struct ChatView: View {
    @Environment(AppModel.self) private var app

    private enum ChatSheet: Identifiable {
        case modelPicker
        case modelSettings(LocalModel)
        case editMessage(ChatMessage)

        var id: String {
            switch self {
            case .modelPicker:
                return "modelPicker"
            case .modelSettings(let model):
                return "modelSettings-\(model.id)"
            case .editMessage(let message):
                return "editMessage-\(message.id)"
            }
        }
    }

    @State private var composerText = ""
    @State private var activeSheet: ChatSheet?
    @State private var showRenameAlert = false
    @State private var renameText = ""
    @State private var showDeleteConfirmation = false
    @State private var isNearBottom = true
    @State private var scrollController = ChatScrollController()
    @State private var expandedReasoningIDs: Set<UUID> = []
    @State private var expandedToolIDs: Set<UUID> = []
    @State private var viewportWidth: CGFloat = 390
    @FocusState private var composerFocused: Bool

    private var isNewChat: Bool {
        app.currentChat?.messages.isEmpty ?? true
    }

    var body: some View {
        // Read the streaming state directly in ChatView.body so SwiftUI
        // definitely invalidates this view even though the transcript and
        // composer live inside escaping view-builder closures.
        let _ = app.chatStore.revision
        let _ = app.generationPhase
        let _ = app.liveTokensPerSecond
        let _ = app.liveMemoryBytes
        let _ = app.liveElapsedSeconds
        let _ = app.isGenerating
        let _ = app.isCompacting
        let _ = app.isStopping
        let _ = expandedReasoningIDs
        let _ = expandedToolIDs
        let _ = isNearBottom

        ZStack(alignment: .leading) {
            HistoryView()
                .environment(app)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background.ignoresSafeArea())
                .scaleEffect(app.isChatsOpen ? 1 : 0.96)
                .offset(x: app.isChatsOpen ? 0 : -24)
                .opacity(app.isChatsOpen ? 1 : 0)
                .allowsHitTesting(app.isChatsOpen)
                .accessibilityHidden(!app.isChatsOpen)
                .zIndex(0)

            chatLayer
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    composer
                }
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: app.isChatsOpen ? 24 : 0,
                        style: .continuous
                    )
                )
                .scaleEffect(app.isChatsOpen ? 0.97 : 1, anchor: .leading)
                .offset(x: app.isChatsOpen ? viewportWidth + 20 : 0)
                .shadow(
                    color: Color.black.opacity(app.isChatsOpen ? 0.22 : 0),
                    radius: 16,
                    x: -6,
                    y: 0
                )
                .zIndex(1)
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.9), value: app.isChatsOpen)
        .simultaneousGesture(
            DragGesture(minimumDistance: 18)
                .onEnded { value in
                    guard !app.isChatsOpen else { return }
                    let horizontal = abs(value.translation.width) > abs(value.translation.height)
                    guard horizontal,
                          value.startLocation.x < 28,
                          value.translation.width > 50 else { return }
                    app.openChats()
                }
        )
        .background(Theme.background.ignoresSafeArea())
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: ChatViewportWidthKey.self, value: proxy.size.width)
            }
        )
        .onPreferenceChange(ChatViewportWidthKey.self) { width in
            if width > 0, abs(width - viewportWidth) > 0.5 {
                viewportWidth = width
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .modelPicker:
                ModelPickerSheet()
                    .environment(app)
            case .modelSettings(let model):
                ModelSettingsView(model: model)
                    .environment(app)
            case .editMessage(let message):
                EditMessageSheet(initialText: message.text) { newText in
                    app.editUserMessage(messageID: message.id, text: newText)
                }
                .environment(app)
            }
        }
        .alert("Rename chat", isPresented: $showRenameAlert) {
            TextField("Chat title", text: $renameText)
            Button("Save") {
                if let id = app.chatStore.currentChatID {
                    app.renameChat(id, title: renameText)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a new title for this conversation.")
        }
        .confirmationDialog(
            "Delete chat?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let id = app.currentChat?.id {
                    app.deleteChat(id)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently removes this conversation from this device.")
        }
        .onChange(of: app.chatStore.currentChatID) { _, _ in
            isNearBottom = true
            expandedReasoningIDs.removeAll()
            expandedToolIDs.removeAll()
            scrollController.startFollowing()
            composerText = ""
            composerFocused = false
        }
        .onChange(of: app.isGenerating) { _, generating in
            if generating {
                isNearBottom = true
                scrollController.startFollowing()
            }
        }
        .onChange(of: app.isCompacting) { _, compacting in
            if compacting {
                isNearBottom = true
                scrollController.startFollowing()
            }
        }
    }

    private var chatLayer: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                Rectangle()
                    .fill(Theme.separator.opacity(0.45))
                    .frame(height: 0.5)
                content
            }
        }
    }

    // MARK: Top bar

    private var selectedIsDownloaded: Bool {
        app.modelManager.isDownloaded(app.selectedModel)
    }

    private var isSelectedLoading: Bool {
        app.engine.loadState == .loading(app.selectedModel.id)
    }

    private var modelTitle: String {
        selectedIsDownloaded ? app.selectedModel.shortName : "Select model"
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            GlassButton(action: { app.openChats() }) {
                VStack(spacing: 6) {
                    Capsule()
                        .fill(Theme.label)
                        .frame(width: 20, height: 2.4)
                    Capsule()
                        .fill(Theme.label)
                        .frame(width: 20, height: 2.4)
                }
                .frame(width: 48, height: 48)
            }
            .accessibilityLabel("Chats, models and settings")

            Spacer(minLength: 4)

            Button {
                if app.modelManager.downloadedModels.isEmpty {
                    app.openModels()
                } else {
                    activeSheet = .modelPicker
                }
            } label: {
                HStack(spacing: 6) {
                    if isSelectedLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.secondaryLabel)
                            .frame(width: 10, height: 10)
                    }
                    Text(modelTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryLabel)
                }
                .padding(.horizontal, 8)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityLabel("Model: \(modelTitle). Tap to change.")

            Spacer(minLength: 4)

            HStack(spacing: 0) {
                if !isNewChat {
                    topBarComposeButton(
                        accessibilityLabel: "New chat",
                        isEnabled: !app.isBusy
                    ) {
                        app.newChat()
                    }
                }

                Menu {
                    Button {
                        beginRenameCurrentChat()
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    .disabled(isNewChat || app.isBusy)

                    Button {
                        if let id = app.currentChat?.id {
                            app.togglePin(id)
                        }
                    } label: {
                        if app.currentChat?.isPinned ?? false {
                            Label("Unpin", systemImage: "pin.slash")
                        } else {
                            Label("Pin", systemImage: "pin")
                        }
                    }
                    .disabled(isNewChat || app.isBusy)

                    Button(role: .destructive) {
                        showDeleteConfirmation = true
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .disabled(isNewChat || app.isBusy)

                    Divider()

                    Button {
                        activeSheet = .modelSettings(app.selectedModel)
                    } label: {
                        Label("Model settings", systemImage: "gearshape")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 18.5, weight: .semibold))
                        .foregroundStyle(Theme.label)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Conversation options")
            }
            .glassControlSurface(Capsule(style: .continuous))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(height: 60)
    }

    private func beginRenameCurrentChat() {
        guard let chat = app.currentChat, !chat.messages.isEmpty else { return }
        renameText = chat.displayTitle
        showRenameAlert = true
    }

    private func topBarComposeButton(
        accessibilityLabel: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image("ComposeIcon")
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .foregroundStyle(Theme.label)
                .frame(width: 26, height: 26)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: Conversation

    @ViewBuilder private var content: some View {
        if let chat = app.currentChat, !chat.messages.isEmpty {
            messageScroll(chat: chat)
                .id(chat.id)
        } else {
            EmptyStateView(
                onOpenModelPicker: { activeSheet = .modelPicker },
                onSuggestion: { prompt in submit(prompt, clearComposer: false) }
            )
        }
    }

    private func messageScroll(chat: ChatSession) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ScrollInteractionObserver(
                    controller: scrollController,
                    onNearBottomChange: { near in
                        if isNearBottom != near {
                            isNearBottom = near
                        }
                    }
                )
                .frame(height: 0)

                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(chat.messages) { message in
                        MessageRow(
                            message: message,
                            expandedReasoningIDs: $expandedReasoningIDs,
                            expandedToolIDs: $expandedToolIDs,
                            onSectionToggle: { scrollController.pauseAutoFollow() },
                            onEditMessage: { target in
                                activeSheet = .editMessage(target)
                            }
                        )
                        .id(message.id)
                    }

                    if app.isCompacting {
                        CompactionProgressRow(status: app.compactionStatus ?? "Compacting conversation…")
                    }

                    Color.clear
                        .frame(height: 1)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 20)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            isNearBottom = true
            scrollController.startFollowing()
            DispatchQueue.main.async {
                scrollController.scrollToBottomIfFollowing()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                scrollController.scrollToBottomIfFollowing()
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !isNearBottom {
                GlassButton(action: {
                    isNearBottom = true
                    scrollController.startFollowing(animated: true)
                }) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.label)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .padding(.trailing, 14)
                .padding(.bottom, 10)
                .accessibilityLabel("Scroll to latest")
            }
        }
    }

    // MARK: Composer

    private var trimmedText: String {
        composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        !trimmedText.isEmpty
    }

    private var primaryDisabled: Bool {
        if app.isStopping { return true }
        if app.isBusy { return false }
        return !canSend
    }

    private var composer: some View {
        VStack(spacing: 5) {
            statusLine
            metricsBar

            HStack(alignment: .bottom, spacing: 2) {
                Button {
                    // Reserved for future attachment and tool actions.
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Theme.label)
                        .frame(width: 42, height: 46)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
                .accessibilityLabel("Add attachment")
                .accessibilityHint("Coming soon")

                TextField("Message", text: $composerText, axis: .vertical)
                    .font(.system(size: 16.5))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1...6)
                    .focused($composerFocused)
                    .submitLabel(.send)
                    .onSubmit {
                        if !app.isBusy { sendFromComposer() }
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 1)

                GlassButton(
                    prominent: canSend && !app.isBusy,
                    isEnabled: !primaryDisabled,
                    action: primaryAction
                ) {
                    ZStack {
                        if app.isStopping {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: app.isBusy ? "stop.fill" : "arrow.up")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(canSend && !app.isBusy ? Color.white : Theme.label)
                        }
                    }
                    .frame(width: 38, height: 38)
                    .contentShape(Circle())
                }
                .padding(.trailing, 4)
                .padding(.bottom, 3)
                .accessibilityLabel(app.isBusy ? "Stop" : "Send message")
            }
            .glassSurface(RoundedRectangle(cornerRadius: 27, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(Theme.background)
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            if app.isCompacting {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.secondaryLabel)
                Text(app.compactionStatus ?? "Compacting conversation…")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(1)
                Spacer(minLength: 0)
            } else if app.isGenerating {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.secondaryLabel)
                Text(app.generationPhase ?? "Working…")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            } else {
                if app.settings.agentModeEnabled && !app.selectedModelSupportsTools {
                    HStack(spacing: 4) {
                        Image(systemName: "globe")
                            .font(.system(size: 10, weight: .medium))
                        Text("Tools unavailable for this model")
                            .font(.caption)
                    }
                    .foregroundStyle(Theme.tertiaryLabel)
                    .accessibilityLabel("This model does not support tool calling.")
                } else {
                    Button {
                        app.settings.agentModeEnabled.toggle()
                        if app.settings.hapticsEnabled { Haptics.impact(.light) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: app.settings.agentModeEnabled ? "globe.americas.fill" : "globe")
                                .font(.system(size: 10, weight: .medium))
                            Text(app.settings.agentModeEnabled ? "Web search on" : "Web search off")
                                .font(.caption)
                        }
                        .foregroundStyle(app.settings.agentModeEnabled ? Theme.accent : Theme.tertiaryLabel)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(app.isBusy)
                    .accessibilityLabel(app.settings.agentModeEnabled ? "Web search on. Tap to turn off." : "Web search off. Tap to turn on.")
                }

                Spacer(minLength: 4)

                if app.currentContextTokens > 0 && app.contextFraction >= 0.5 {
                    Button("Compact") {
                        app.compactCurrentChat()
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
                    .disabled(app.isBusy)
                }
            }
        }
        .frame(height: 18)
        .padding(.horizontal, 4)
    }

    private var metricsBar: some View {
        HStack(spacing: 10) {
            metricChip(icon: "speedometer", text: tokensPerSecondText)
            metricChip(icon: "doc.text", text: contextText)
            metricChip(icon: "memorychip", text: memoryText)
            if app.isGenerating || app.liveElapsedSeconds > 0 {
                metricChip(icon: "timer", text: elapsedText)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(height: 16)
    }

    private func metricChip(icon: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(Theme.secondaryLabel)
    }

    private var tokensPerSecondText: String {
        if let speed = app.liveTokensPerSecond, speed > 0 {
            return String(format: "%.1f tok/s", speed)
        }
        return app.isGenerating ? "… tok/s" : "— tok/s"
    }

    private var contextText: String {
        let tokens = app.isGenerating
            ? (app.liveContextTokens ?? app.currentContextTokens)
            : app.currentContextTokens
        return "ctx \(ModelFormat.tokens(tokens))/\(ModelFormat.context(app.contextLimit))"
    }

    private var memoryText: String {
        let bytes = app.liveMemoryBytes
        return bytes > 0 ? "RAM \(ModelFormat.bytes(Int64(bytes)))" : "RAM —"
    }

    private var elapsedText: String {
        if let first = app.liveFirstTokenSeconds, first > 0 {
            return String(format: "%.1fs · ttft %.2fs", app.liveElapsedSeconds, first)
        }
        return String(format: "%.1fs", app.liveElapsedSeconds)
    }

    private func primaryAction() {
        if app.isBusy {
            app.stopCurrentWork()
        } else {
            sendFromComposer()
        }
    }

    private func sendFromComposer() {
        guard canSend, !app.isBusy else { return }
        if submit(composerText, clearComposer: true) {
            // Sending ends the current keyboard session, like a normal AI chat app.
            composerFocused = false
        }
    }

    @discardableResult
    private func submit(_ prompt: String, clearComposer: Bool) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !app.isBusy else { return false }
        isNearBottom = true
        scrollController.startFollowing()
        let sent = app.sendMessage(text)
        if sent {
            if clearComposer { composerText = "" }
            scrollController.startFollowing()
        }
        return sent
    }
}

private struct EditMessageSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    let onSave: (String) -> Void
    @FocusState private var focused: Bool

    init(initialText: String, onSave: @escaping (String) -> Void) {
        _text = State(initialValue: initialText)
        self.onSave = onSave
    }

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Editing this message removes the replies after it and generates a new response.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryLabel)
                    .padding(.horizontal, 4)

                TextEditor(text: $text)
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.label)
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 190)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Theme.secondaryBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Theme.separator.opacity(0.6), lineWidth: 0.5)
                    )

                Spacer(minLength: 0)
            }
            .padding(16)
            .background(Theme.background)
            .navigationTitle("Edit message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard !trimmedText.isEmpty else { return }
                        onSave(trimmedText)
                        dismiss()
                    }
                    .disabled(trimmedText.isEmpty)
                }
            }
        }
        .onAppear {
            focused = true
        }
    }
}
