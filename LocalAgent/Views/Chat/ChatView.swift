import Foundation
import SwiftUI
import UIKit

/// Observes the underlying `UIScrollView` pan gesture and scroll geometry so
/// streaming auto-follow stops immediately when the user drags (including
/// during deceleration) and resumes only when they return to the bottom.
private struct ScrollInteractionObserver: UIViewRepresentable {
    var onInteractionChange: (Bool) -> Void
    var onNearBottomChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onInteractionChange: onInteractionChange,
            onNearBottomChange: onNearBottomChange
        )
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        context.coordinator.attach(from: view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onInteractionChange = onInteractionChange
        context.coordinator.onNearBottomChange = onNearBottomChange
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject {
        var onInteractionChange: (Bool) -> Void
        var onNearBottomChange: (Bool) -> Void
        private weak var scrollView: UIScrollView?
        private var observations: [NSKeyValueObservation] = []
        private var isInteracting = false
        private var lastNearBottom = true
        private var attempts = 0
        private var isWaitingForDeceleration = false

        init(
            onInteractionChange: @escaping (Bool) -> Void,
            onNearBottomChange: @escaping (Bool) -> Void
        ) {
            self.onInteractionChange = onInteractionChange
            self.onNearBottomChange = onNearBottomChange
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
            scrollView = nil
        }

        private func observe(_ scrollView: UIScrollView) {
            self.scrollView = scrollView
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
            DispatchQueue.main.async { [weak self] in
                self?.checkScrollState()
            }
        }

        private func checkScrollState() {
            guard let scrollView else { return }
            let interacting = scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
            if interacting {
                setInteracting(true)
                pollDeceleration()
            } else if isInteracting {
                pollDeceleration()
            }
            let visibleBottom = scrollView.contentOffset.y
                + scrollView.bounds.height
                - scrollView.adjustedContentInset.bottom
            let distance = scrollView.contentSize.height - visibleBottom
            let near = distance <= 110
            if near != lastNearBottom {
                lastNearBottom = near
                if Thread.isMainThread {
                    onNearBottomChange(near)
                } else {
                    let callback = onNearBottomChange
                    DispatchQueue.main.async { callback(near) }
                }
            }
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                setInteracting(true)
                pollDeceleration()
            case .ended, .cancelled, .failed:
                pollDeceleration()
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
                    self.setInteracting(false)
                    return
                }
                if scrollView.isDragging || scrollView.isDecelerating || scrollView.isTracking {
                    self.scheduleDecelerationCheck()
                } else {
                    self.isWaitingForDeceleration = false
                    self.setInteracting(false)
                }
            }
        }

        private func setInteracting(_ active: Bool) {
            guard isInteracting != active else { return }
            isInteracting = active
            if Thread.isMainThread {
                onInteractionChange(active)
            } else {
                let callback = onInteractionChange
                DispatchQueue.main.async { callback(active) }
            }
        }
    }
}

struct ChatView: View {
    @Environment(AppModel.self) private var app

    private enum ChatSheet: String, Identifiable {
        case modelPicker
        case modelSettings
        var id: String { rawValue }
    }

    @State private var composerText = ""
    @State private var activeSheet: ChatSheet?
    @State private var isNearBottom = true
    @State private var autoFollow = true
    @State private var forceScroll = false
    @State private var isUserScrolling = false
    @State private var scrollNudge = 0
    @FocusState private var composerFocused: Bool

    private let bottomID = "chat-bottom-anchor"

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                chatLayer
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        composer
                    }

                if app.isChatsOpen {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            app.closeChats()
                        }
                        .transition(.opacity)
                        .zIndex(1)

                    HistoryView()
                        .environment(app)
                        .frame(width: drawerWidth(for: geometry.size.width))
                        .frame(maxHeight: .infinity)
                        .background(
                            UnevenRoundedRectangle(
                                bottomTrailingRadius: 16,
                                topTrailingRadius: 16,
                                style: .continuous
                            )
                            .fill(Theme.background)
                        )
                        .clipShape(
                            UnevenRoundedRectangle(
                                bottomTrailingRadius: 16,
                                topTrailingRadius: 16,
                                style: .continuous
                            )
                        )
                        .shadow(color: Color.black.opacity(0.16), radius: 14, x: 4, y: 0)
                        .transition(.move(edge: .leading))
                        .zIndex(2)
                }
            }
            .animation(.easeOut(duration: 0.22), value: app.isChatsOpen)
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
        }
        .background(Theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .modelPicker:
                ModelPickerSheet()
                    .environment(app)
            case .modelSettings:
                ModelSettingsView(model: app.selectedModel)
                    .environment(app)
            }
        }
        .onChange(of: app.chatStore.currentChatID) { _, _ in
            isNearBottom = true
            autoFollow = true
            forceScroll = true
            isUserScrolling = false
            composerText = ""
            composerFocused = false
        }
        .onChange(of: app.isGenerating) { _, generating in
            if generating {
                forceScroll = true
                autoFollow = true
                isNearBottom = true
                isUserScrolling = false
                scrollNudge &+= 1
            }
        }
        .onChange(of: app.isCompacting) { _, compacting in
            if compacting {
                forceScroll = true
                autoFollow = true
                isNearBottom = true
                isUserScrolling = false
                scrollNudge &+= 1
            }
        }
    }

    private func drawerWidth(for totalWidth: CGFloat) -> CGFloat {
        min(max(280, totalWidth * 0.84), 360)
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
        ZStack {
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
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryLabel)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Model: \(modelTitle). Tap to change.")

            HStack(spacing: 0) {
                TopBarIconButton(systemName: "line.3.horizontal", accessibilityLabel: "Chats, models and settings") {
                    app.openChats()
                }

                Spacer(minLength: 4)

                Button {
                    activeSheet = .modelSettings
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Theme.label)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(app.selectedModel.shortName) settings")

                TopBarIconButton(
                    systemName: "square.and.pencil",
                    accessibilityLabel: "New chat",
                    isEnabled: !app.isBusy
                ) {
                    app.newChat()
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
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
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ScrollInteractionObserver(
                            onInteractionChange: { interacting in
                                handleScrollInteraction(interacting)
                            },
                            onNearBottomChange: { near in
                                handleNearBottomChange(near)
                            }
                        )
                        .frame(height: 0)

                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(chat.messages) { message in
                                MessageRow(message: message)
                                    .id(message.id)
                            }

                            if app.isCompacting {
                                CompactionProgressRow(status: app.compactionStatus ?? "Compacting conversation…")
                            }

                            Color.clear
                                .frame(height: 1)
                                .id(bottomID)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 20)
                    }
                }
                .coordinateSpace(name: "chatScroll")
                .scrollDismissesKeyboard(.interactively)
                .onAppear {
                    isNearBottom = true
                    autoFollow = true
                    DispatchQueue.main.async {
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        guard self.autoFollow, !self.isUserScrolling else { return }
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        guard self.autoFollow, !self.isUserScrolling else { return }
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    }
                }
                .onChange(of: geometry.size.height) { _, _ in
                    guard autoFollow, !isUserScrolling else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    }
                }
                .onChange(of: app.scrollTick) { _, _ in
                    scrollToBottom(proxy)
                }
                .onChange(of: scrollNudge) { _, _ in
                    scrollToBottom(proxy)
                }
                .overlay(alignment: .bottomTrailing) {
                    if !isNearBottom {
                        Button {
                            isNearBottom = true
                            autoFollow = true
                            forceScroll = false
                            isUserScrolling = false
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(bottomID, anchor: .bottom)
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.label)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(Theme.secondaryBackground))
                                .overlay(Circle().stroke(Theme.separator.opacity(0.35), lineWidth: 0.5))
                                .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 14)
                        .padding(.bottom, 10)
                        .accessibilityLabel("Scroll to latest")
                    }
                }
            }
        }
    }

    private func handleScrollInteraction(_ interacting: Bool) {
        if interacting {
            if !isUserScrolling {
                isUserScrolling = true
                autoFollow = false
                forceScroll = false
            }
        } else {
            isUserScrolling = false
            if isNearBottom {
                autoFollow = true
            }
        }
    }

    private func handleNearBottomChange(_ near: Bool) {
        if near {
            isNearBottom = true
            if !isUserScrolling {
                autoFollow = true
            }
        } else if isUserScrolling || !app.isBusy {
            // While generating at the bottom, growing content can momentarily
            // look far from the anchor; only a real scroll pauses follow.
            isNearBottom = false
            autoFollow = false
            forceScroll = false
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        guard !isUserScrolling, autoFollow || forceScroll else { return }
        proxy.scrollTo(bottomID, anchor: .bottom)
        forceScroll = false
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

    private var sendCircleColor: Color {
        if app.isBusy { return Theme.label }
        return canSend ? Theme.accent : Theme.fill
    }

    private var sendIconColor: Color {
        if app.isBusy { return Theme.background }
        return canSend ? Color.white : Theme.tertiaryLabel
    }

    private var composer: some View {
        VStack(spacing: 5) {
            statusLine
            metricsBar

            HStack(alignment: .bottom, spacing: 4) {
                TextField("Message", text: $composerText, axis: .vertical)
                    .font(.system(size: 16.5))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1...6)
                    .focused($composerFocused)
                    .submitLabel(.send)
                    .onSubmit {
                        if !app.isBusy { sendFromComposer() }
                    }
                    .padding(.leading, 16)
                    .padding(.vertical, 11)
                    .padding(.trailing, 2)

                Button(action: primaryAction) {
                    ZStack {
                        Circle()
                            .fill(sendCircleColor)
                            .frame(width: 36, height: 36)
                        if app.isStopping {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Theme.background)
                        } else {
                            Image(systemName: app.isBusy ? "stop.fill" : "arrow.up")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(sendIconColor)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(primaryDisabled)
                .padding(.trailing, 2)
                .padding(.bottom, 1)
                .accessibilityLabel(app.isBusy ? "Stop" : "Send message")
            }
            .background(
                RoundedRectangle(cornerRadius: 25, style: .continuous)
                    .fill(Theme.secondaryBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 25, style: .continuous)
                    .stroke(composerFocused ? Theme.accent.opacity(0.45) : Theme.separator.opacity(0.3), lineWidth: composerFocused ? 1.2 : 0.8)
            )
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(Theme.background)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.separator.opacity(0.3))
                .frame(height: 0.5)
        }
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            if app.isVerifyingAnswer {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.secondaryLabel)
                Text("Checking answer against sources…")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(1)
                Spacer(minLength: 0)
            } else if app.isResearching {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.secondaryLabel)
                Text(app.researchStatus ?? "Researching web sources…")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(1)
                Spacer(minLength: 0)
            } else if app.isCompacting {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.secondaryLabel)
                Text(app.compactionStatus ?? "Compacting conversation…")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(1)
                Spacer(minLength: 0)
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
        forceScroll = true
        autoFollow = true
        isNearBottom = true
        isUserScrolling = false
        let sent = app.sendMessage(text)
        if sent {
            if clearComposer { composerText = "" }
        } else {
            forceScroll = false
        }
        return sent
    }
}
