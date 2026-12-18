import SwiftUI
import UIKit

struct MessageRow: View {
    let message: ChatMessage

    var body: some View {
        switch message.role {
        case .user:
            UserMessageView(message: message)
        case .assistant:
            AssistantMessageView(message: message)
        case .notice:
            CompactionNoticeView(message: message)
        }
    }
}

// MARK: - User

struct UserMessageView: View {
    let message: ChatMessage

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Spacer(minLength: 44)
            Text(message.text)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(.white)
                .lineSpacing(3)
                .textSelection(.enabled)
                .padding(.horizontal, 15)
                .padding(.vertical, 11)
                .background(
                    Theme.userBubbleGradient,
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = message.text
                        Haptics.impact(.light)
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

// MARK: - Assistant

struct AssistantMessageView: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage

    @State private var copied = false

    private var hasRunningTool: Bool {
        message.toolActivities.contains { $0.status == .running }
    }

    private var thinkingIsActive: Bool {
        message.isStreaming && message.thinking.isEmpty == false && message.text.isEmpty && !hasRunningTool
    }

    private var showTypingIndicator: Bool {
        message.isStreaming && message.text.isEmpty && !hasRunningTool && !thinkingIsActive
    }

    private var streamingStatus: String {
        if let running = message.toolActivities.last(where: { $0.status == .running }) {
            return "Using \(running.displayName.lowercased())…"
        }
        if thinkingIsActive { return "Thinking…" }
        if message.text.isEmpty { return "Working…" }
        return "Writing…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                AgentAvatar(size: 22)
                Text("LocalAgent")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.textSecondary)
                if message.isStreaming {
                    Text(streamingStatus)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(DateDisplay.clock(message.createdAt))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
            }

            if !message.thinking.isEmpty {
                ThinkingCard(text: message.thinking, isActive: thinkingIsActive)
            }

            if !message.toolActivities.isEmpty {
                ToolActivityList(activities: message.toolActivities)
            }

            if !message.text.isEmpty {
                MarkdownContentView(markdown: message.text)
                if message.isStreaming {
                    StreamingCursor()
                }
            }

            if showTypingIndicator {
                TypingIndicator()
            }

            if let notice = message.notice, !notice.isEmpty {
                NoticeBanner(message: message, notice: notice, kind: message.noticeKind ?? (message.isError ? .error : .info))
            }

            if !message.sources.isEmpty {
                SourcesStrip(sources: message.sources)
            }

            if !message.isStreaming {
                footer
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let stats = message.stats {
                if let speed = stats.tokensPerSecond, speed > 0 {
                    Label(String(format: "%.1f tok/s", speed), systemImage: "bolt.fill")
                }
                if let tokens = stats.completionTokens, tokens > 0 {
                    Text("\(tokens) tokens")
                }
                if let ttft = stats.timeToFirstToken, ttft > 0.05 {
                    Text(String(format: "%.1fs to first token", ttft))
                }
            }
            Spacer(minLength: 4)
            if !message.text.isEmpty {
                Button {
                    copyText()
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(copied ? Theme.success : Theme.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.system(size: 11, weight: .medium, design: .rounded))
        .foregroundStyle(Theme.textTertiary)
        .padding(.top, 1)
    }

    private func copyText() {
        UIPasteboard.general.string = message.text
        if app.settings.hapticsEnabled { Haptics.impact(.light) }
        withAnimation(.easeInOut(duration: 0.15)) { copied = true }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            withAnimation(.easeInOut(duration: 0.2)) { copied = false }
        }
    }
}

// MARK: - Thinking

struct ThinkingCard: View {
    let text: String
    let isActive: Bool

    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if isActive {
                        ProgressView()
                            .scaleEffect(0.55)
                            .frame(width: 14, height: 14)
                            .tint(Theme.accentTertiary)
                    } else {
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accentTertiary)
                    }
                    Text(isActive ? "Thinking…" : "Thought process")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 4)
                    Text(expanded ? "Hide" : "Show")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.surfaceAlt.opacity(0.75))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.border.opacity(0.8), lineWidth: 1)
        )
        .onAppear { expanded = isActive }
        .onChange(of: isActive) { _, active in
            withAnimation(.easeInOut(duration: 0.2)) { expanded = active }
        }
    }
}

// MARK: - Tool activity

struct ToolActivityList: View {
    let activities: [ToolActivity]

    @State private var expandedIDs: Set<UUID> = []

    private var runningCount: Int {
        activities.filter { $0.status == .running }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("Agent activity")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(Theme.textSecondary)
                    .textCase(.uppercase)
                Spacer()
                if runningCount > 0 {
                    Text("\(runningCount) running")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                } else {
                    Text("\(activities.count) step\(activities.count == 1 ? "" : "s")")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 7)

            ForEach(activities.indices, id: \.self) { index in
                let activity = activities[index]
                if index > 0 {
                    Rectangle()
                        .fill(Theme.border.opacity(0.7))
                        .frame(height: 0.5)
                        .padding(.leading, 52)
                }
                ToolActivityRow(
                    activity: activity,
                    isExpanded: expandedIDs.contains(activity.id),
                    onToggle: { toggle(activity.id) }
                )
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }

    private func toggle(_ id: UUID) {
        withAnimation(.easeInOut(duration: 0.18)) {
            if expandedIDs.contains(id) {
                expandedIDs.remove(id)
            } else {
                expandedIDs.insert(id)
            }
        }
    }
}

struct ToolActivityRow: View {
    let activity: ToolActivity
    let isExpanded: Bool
    let onToggle: () -> Void

    private var tint: Color {
        switch activity.status {
        case .running: return Theme.accent
        case .succeeded: return Theme.accentSecondary
        case .failed: return Theme.warning
        }
    }

    var body: some View {
        Button(action: onToggle) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(tint.opacity(0.13))
                        Image(systemName: activity.iconName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                    .frame(width: 30, height: 30)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(activity.displayName)
                                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(Theme.textPrimary)
                            statusIcon
                            if let duration = activity.duration {
                                Text(String(format: "%.1fs", duration))
                                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }
                        Text(activity.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(isExpanded ? 4 : 1)
                            .multilineTextAlignment(.leading)
                        if activity.status != .running, let summary = activity.resultSummary, !summary.isEmpty {
                            Text(summary)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(activity.status == .failed ? Theme.warning : Theme.success)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .padding(.top, 8)
                }

                if isExpanded, let preview = activity.resultPreview, !preview.isEmpty {
                    Text(preview)
                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .lineSpacing(2)
                        .lineLimit(12)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Theme.surfaceAlt)
                        )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var statusIcon: some View {
        switch activity.status {
        case .running:
            ProgressView()
                .scaleEffect(0.5)
                .frame(width: 12, height: 12)
                .tint(Theme.accent)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.success)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.warning)
        }
    }
}

// MARK: - Sources

struct SourcesStrip: View {
    let sources: [SourceReference]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Sources")
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .tracking(0.6)
                .foregroundStyle(Theme.textTertiary)
                .textCase(.uppercase)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(sources) { source in
                        Link(destination: source.url) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    Image(systemName: "globe")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(source.domain)
                                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(Theme.accent)

                                Text(source.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.textPrimary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                Spacer(minLength: 0)

                                HStack(spacing: 3) {
                                    Text("Open source")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(Theme.textTertiary)
                            }
                            .padding(11)
                            .frame(width: 194, height: 102, alignment: .topLeading)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Theme.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Theme.border, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }
}

// MARK: - Notices

struct NoticeBanner: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage
    let notice: String
    let kind: NoticeKind

    private var tint: Color {
        switch kind {
        case .error: return Theme.danger
        case .warning, .contextFull: return Theme.warning
        case .info, .compaction: return Theme.accent
        }
    }

    private var icon: String {
        switch kind {
        case .error: return "exclamationmark.octagon.fill"
        case .warning, .contextFull: return "exclamationmark.triangle.fill"
        case .info, .compaction: return "info.circle.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.top, 1)
                Text(notice)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(kind == .error ? Theme.textPrimary : Theme.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if kind == .contextFull && app.canCompactCurrentChat && !app.isBusy {
                HStack(spacing: 8) {
                    Button {
                        app.compactCurrentChat()
                    } label: {
                        Label("Compact into memory", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.accent))

                    Button("New chat") {
                        app.newChat()
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.textSecondary))
                    .frame(width: 100)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(tint.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(tint.opacity(0.26), lineWidth: 1)
        )
    }
}

// MARK: - Compaction notice

struct CompactionNoticeView: View {
    let message: ChatMessage

    @State private var showMemory = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Theme.accent.opacity(0.13))
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.accent)
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Memory refreshed")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                    Text(message.text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            if !message.thinking.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showMemory.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Text(showMemory ? "Hide memory note" : "View memory note")
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(showMemory ? 180 : 0))
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .padding(.leading, 40)

                if showMemory {
                    Text(message.thinking)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Theme.surfaceAlt)
                        )
                        .padding(.leading, 40)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 18)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Theme.accent.opacity(0.28), lineWidth: 1)
        )
    }
}

// MARK: - Small animated bits

struct TypingIndicator: View {
    @Environment(AppModel.self) private var app
    @State private var phase = 0

    private var statusText: String {
        if app.settings.agentModeEnabled && app.settings.thinkingEnabled {
            return "Thinking"
        }
        return "Working"
    }

    var body: some View {
        HStack(spacing: 7) {
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 6, height: 6)
                        .opacity(phase == index ? 1 : 0.28)
                        .scaleEffect(phase == index ? 1.15 : 1)
                }
            }
            Text("\(statusText)…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.vertical, 3)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 320_000_000)
                withAnimation(.easeInOut(duration: 0.2)) {
                    phase = (phase + 1) % 3
                }
            }
        }
    }
}

struct StreamingCursor: View {
    @State private var visible = true

    var body: some View {
        Capsule()
            .fill(Theme.accent)
            .frame(width: 8, height: 14)
            .opacity(visible ? 1 : 0.15)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                    visible = false
                }
            }
            .accessibilityHidden(true)
    }
}

struct CompactionProgressCard: View {
    let status: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.12))
                ProgressView()
                    .scaleEffect(0.7)
                    .tint(Theme.accent)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 3) {
                Text("Compacting conversation")
                    .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.textPrimary)
                Text("\(status) The full transcript stays visible above; the model receives a compact memory note.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 16)
    }
}
