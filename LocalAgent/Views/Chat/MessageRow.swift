import Foundation
import SwiftUI
import UIKit

struct MessageRow: View {
    let message: ChatMessage
    @Binding var expandedReasoningIDs: Set<UUID>
    @Binding var expandedToolIDs: Set<UUID>
    let onSectionToggle: () -> Void

    var body: some View {
        switch message.role {
        case .user:
            UserMessageRow(message: message)
        case .assistant:
            AssistantMessageRow(
                message: message,
                expandedReasoningIDs: $expandedReasoningIDs,
                expandedToolIDs: $expandedToolIDs,
                onSectionToggle: onSectionToggle
            )
        case .notice:
            CompactionNoticeRow(message: message)
        }
    }
}

// MARK: - User

struct UserMessageRow: View {
    let message: ChatMessage

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 52)
            Text(message.text)
                .font(.system(size: 16.5))
                .foregroundStyle(Theme.label)
                .lineSpacing(3)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    Theme.accentSoft,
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

struct AssistantMessageRow: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage
    @Binding var expandedReasoningIDs: Set<UUID>
    @Binding var expandedToolIDs: Set<UUID>
    let onSectionToggle: () -> Void

    @State private var copied = false

    private var hasRunningTool: Bool {
        message.toolActivities.contains { $0.status == .running }
    }

    private var hasVisibleContent: Bool {
        if let parts = message.parts, !parts.isEmpty {
            return parts.contains { part in
                switch part.kind {
                case .thinking:
                    return !part.text.isEmpty
                case .text:
                    return !part.text.isEmpty
                case .tool:
                    return true
                }
            }
        }
        return !message.thinking.isEmpty || !message.text.isEmpty || !message.toolActivities.isEmpty
    }

    private var showWaiting: Bool {
        message.isStreaming && !hasVisibleContent
    }

    private var isModelLoading: Bool {
        if case .loading(let id) = app.engine.loadState {
            return id == app.selectedModel.id
        }
        return false
    }

    private var waitingText: String {
        if let phase = app.generationPhase, !phase.isEmpty {
            return phase
        }
        if isModelLoading && message.toolActivities.isEmpty && message.thinking.isEmpty {
            return "Loading model…"
        }
        if message.toolActivities.isEmpty {
            return app.selectedModelThinkingEnabled ? "Thinking…" : "Working…"
        }
        return "Working…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let parts = message.parts, !parts.isEmpty {
                ForEach(parts) { part in
                    switch part.kind {
                    case .thinking:
                        if !part.text.isEmpty {
                            ThinkingSection(
                                id: part.id,
                                text: part.text,
                                isActive: message.isStreaming && part.id == parts.last?.id,
                                expandedIDs: $expandedReasoningIDs,
                                onToggle: onSectionToggle
                            )
                        }
                    case .text:
                        if !part.text.isEmpty {
                            MarkdownContentView(markdown: part.text)
                        }
                    case .tool:
                        if let activityID = part.toolActivityID,
                           let activity = message.toolActivities.first(where: { $0.id == activityID }) {
                            ToolActivitySection(
                                activities: [activity],
                                expandedIDs: $expandedToolIDs,
                                onToggle: onSectionToggle
                            )
                        }
                    }
                }
            } else {
                if !message.thinking.isEmpty {
                    ThinkingSection(
                        id: message.id,
                        text: message.thinking,
                        isActive: message.isStreaming && message.text.isEmpty && !hasRunningTool,
                        expandedIDs: $expandedReasoningIDs,
                        onToggle: onSectionToggle
                    )
                }

                if !message.toolActivities.isEmpty {
                    ToolActivitySection(
                        activities: message.toolActivities,
                        expandedIDs: $expandedToolIDs,
                        onToggle: onSectionToggle
                    )
                }

                if !message.text.isEmpty {
                    MarkdownContentView(markdown: message.text)
                }
            }

            if showWaiting {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.secondaryLabel)
                    Text(waitingText)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryLabel)
                }
                .padding(.vertical, 2)
            }

            if let notice = message.notice, !notice.isEmpty {
                NoticeRow(
                    message: message,
                    notice: notice,
                    kind: message.noticeKind ?? (message.isError ? .error : .info)
                )
            }

            if !message.sources.isEmpty {
                SourcesSection(sources: message.sources)
            }

            if !message.isStreaming && !message.text.isEmpty {
                HStack {
                    Spacer()
                    Button {
                        copyText()
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(copied ? Theme.green : Theme.tertiaryLabel)
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(copied ? "Copied" : "Copy response")
                }
                .padding(.top, -4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func copyText() {
        UIPasteboard.general.string = message.text
        if app.settings.hapticsEnabled { Haptics.impact(.light) }
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    }
}

// MARK: - Thinking

struct ThinkingSection: View {
    let id: UUID
    let text: String
    let isActive: Bool
    @Binding var expandedIDs: Set<UUID>
    let onToggle: () -> Void

    private var expanded: Bool {
        expandedIDs.contains(id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                onToggle()
                if expandedIDs.contains(id) {
                    expandedIDs.remove(id)
                } else {
                    expandedIDs.insert(id)
                }
            } label: {
                HStack(spacing: 6) {
                    if isActive {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.secondaryLabel)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.secondaryLabel)
                    }
                    Text(isActive ? "Thinking…" : "Thought process")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.secondaryLabel)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryLabel)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Text(text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
                    .padding(.leading, 11)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Theme.separator.opacity(0.7))
                            .frame(width: 2)
                    }
                    .padding(.leading, 3)
            }
        }
    }
}

// MARK: - Tool activity

struct ToolActivitySection: View {
    let activities: [ToolActivity]
    @Binding var expandedIDs: Set<UUID>
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(activities) { activity in
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        onToggle()
                        toggle(activity.id)
                    } label: {
                        HStack(spacing: 7) {
                            statusIcon(activity)
                                .frame(width: 16, height: 16)
                            Text(title(for: activity))
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Theme.secondaryLabel)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Theme.tertiaryLabel)
                                .rotationEffect(.degrees(expandedIDs.contains(activity.id) ? 90 : 0))
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if expandedIDs.contains(activity.id) {
                        VStack(alignment: .leading, spacing: 8) {
                            if activity.toolName == "deep_research" {
                                if !(activity.researchTrace ?? []).filter({ $0.tool != nil }).isEmpty {
                                    ResearchToolCallList(
                                        events: (activity.researchTrace ?? []).filter { $0.tool != nil }
                                    )
                                } else if let trace = activity.researchTrace, !trace.isEmpty {
                                    ResearchTraceTimeline(events: trace)
                                } else if activity.status == .running {
                                    HStack(spacing: 7) {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(Theme.secondaryLabel)
                                        Text("Waiting for the first research tool call…")
                                            .font(.footnote)
                                            .foregroundStyle(Theme.secondaryLabel)
                                    }
                                    .padding(.vertical, 3)
                                } else if let preview = activity.resultPreview, !preview.isEmpty {
                                    Text(preview)
                                        .font(.footnote)
                                        .foregroundStyle(Theme.secondaryLabel)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                            } else {
                                AgentToolCallCard(
                                    toolName: activity.toolName,
                                    input: activity.detail,
                                    output: activity.status == .running
                                        ? nil
                                        : (activity.resultPreview ?? activity.resultSummary),
                                    isError: activity.status == .failed,
                                    isRunning: activity.status == .running,
                                    urlString: activity.sources.first?.url.absoluteString
                                )
                            }
                        }
                        .padding(.leading, 23)
                        .padding(.trailing, 2)
                    }
                }
            }
        }
    }

    private func toggle(_ id: UUID) {
        if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
    }

    @ViewBuilder private func statusIcon(_ activity: ToolActivity) -> some View {
        switch activity.status {
        case .running:
            ProgressView()
                .controlSize(.small)
                .tint(Theme.secondaryLabel)
        case .succeeded:
            Image(systemName: activity.iconName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.secondaryLabel)
        case .failed:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.orange)
        }
    }

    private func title(for activity: ToolActivity) -> String {
        if activity.status == .running {
            if let summary = activity.resultSummary, !summary.isEmpty {
                return summary
            }
            switch activity.toolName {
            case "deep_research": return "Researching multiple sources…"
            case "websearch", "web_search": return "Searching the web…"
            case "webfetch", "fetch_url": return "Reading page…"
            case "todowrite": return "Updating plan…"
            case "current_datetime": return "Checking the time…"
            default: return "\(activity.displayName)…"
            }
        }
        if activity.status == .failed {
            return "\(activity.displayName) failed"
        }
        if let summary = activity.resultSummary, !summary.isEmpty {
            return "\(activity.displayName) · \(summary)"
        }
        return activity.displayName
    }
}

// MARK: - Agent tool call cards

struct AgentToolCallCard: View {
    let toolName: String
    let input: String
    let output: String?
    let isError: Bool
    let isRunning: Bool
    let urlString: String?

    private var iconName: String {
        switch toolName {
        case "websearch": return "magnifyingglass"
        case "webfetch": return "doc.text.magnifyingglass"
        case "todowrite": return "checklist"
        case "current_datetime": return "clock"
        case "plan_research": return "sparkles"
        case "fetch_url": return "doc.text.magnifyingglass"
        case "read_more": return "plus.magnifyingglass"
        case "verify_answer": return "checkmark.seal"
        case "plan_followup": return "scope"
        case "followup_research": return "arrow.clockwise.circle"
        case "repair_answer": return "wand.and.rays"
        default: return "wrench.and.screwdriver"
        }
    }

    private var tint: Color {
        if isError { return Theme.orange }
        switch toolName {
        case "webfetch", "fetch_url", "verify_answer": return Theme.green
        case "websearch", "plan_research", "todowrite", "followup_research": return Theme.accent
        default: return Theme.secondaryLabel
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 15, height: 15)
                Text(toolName)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tint)
                if let urlString, let url = URL(string: urlString) {
                    Link(destination: url) {
                        HStack(spacing: 2) {
                            Text(url.host?.replacingOccurrences(of: "www.", with: "") ?? urlString)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Theme.accent)
                    }
                }
                Spacer(minLength: 0)
                if isRunning {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.secondaryLabel)
                } else if isError {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.orange)
                }
            }
            if !input.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("input")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryLabel)
                    Text(input)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.label)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(7)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Theme.fill.opacity(0.55))
                        )
                }
            }
            if let output, !output.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("output")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryLabel)
                    Text(output)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryLabel)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.secondaryBackground)
        )
    }
}

// MARK: - Research tool calls

struct ResearchToolCallList: View {
    let events: [ResearchTraceEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                ResearchToolCallRow(event: event)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ResearchToolCallRow: View {
    let event: ResearchTraceEvent

    private var toolName: String {
        event.tool ?? event.phase
    }

    private var iconName: String {
        switch toolName {
        case "plan_research": return "sparkles"
        case "web_search": return "magnifyingglass"
        case "fetch_url": return "doc.text.magnifyingglass"
        case "read_more": return "plus.magnifyingglass"
        case "verify_answer": return "checkmark.seal"
        case "plan_followup": return "scope"
        case "followup_research": return "arrow.clockwise.circle"
        case "repair_answer": return "wand.and.rays"
        default: return "wrench.and.screwdriver"
        }
    }

    private var tint: Color {
        if event.isError == true { return Theme.orange }
        switch toolName {
        case "fetch_url", "verify_answer": return Theme.green
        case "plan_research", "web_search", "followup_research": return Theme.accent
        default: return Theme.secondaryLabel
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 15, height: 15)
                Text(toolName)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tint)
                if let urlString = event.url, let url = URL(string: urlString) {
                    Link(destination: url) {
                        HStack(spacing: 2) {
                            Text(url.host?.replacingOccurrences(of: "www.", with: "") ?? urlString)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Theme.accent)
                    }
                }
                Spacer(minLength: 0)
                if event.isError == true {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.orange)
                }
            }
            if let arguments = event.arguments, !arguments.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("input")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryLabel)
                    Text(arguments)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.label)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(7)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Theme.fill.opacity(0.55))
                        )
                }
            }
            if let output = event.output, !output.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("output")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryLabel)
                    Text(output)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryLabel)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.secondaryBackground)
        )
    }
}

// MARK: - Research trace timeline

struct ResearchTraceTimeline: View {
    let events: [ResearchTraceEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                ResearchTraceEventRow(event: event)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.secondaryBackground)
        )
    }
}

struct ResearchTraceEventRow: View {
    let event: ResearchTraceEvent

    private var appearance: (icon: String, label: String, color: Color) {
        switch event.phase {
        case "thought":
            return ("sparkles", "Thinking", Theme.accent)
        case "start":
            return ("play.circle", "Research started", Theme.secondaryLabel)
        case "state":
            return ("clock.arrow.circlepath", "Prior research", Theme.secondaryLabel)
        case "model-plan":
            return ("list.bullet.rectangle", "Planner decision", Theme.accent)
        case "search":
            return ("magnifyingglass", "Search", Theme.accent)
        case "source":
            return ("globe", "Read page", Theme.green)
        case "skip":
            return ("arrow.uturn.forward", "Skipped", Theme.tertiaryLabel)
        case "fetch-failed":
            return ("exclamationmark.triangle", "Fetch failed", Theme.orange)
        case "round":
            return ("arrow.triangle.2.circlepath", "Evidence round", Theme.secondaryLabel)
        case "agent-expand":
            return ("plus.magnifyingglass", "Expand evidence", Theme.accent)
        case "agent-rescue":
            return ("arrow.triangle.branch", "Gap search", Theme.accent)
        case "agent-finish":
            return ("checkmark.circle", "Finished", Theme.green)
        case "budget":
            return ("clock", "Budget", Theme.orange)
        case "fallback-plan":
            return ("wand.and.stars", "Fallback plan", Theme.orange)
        case "evidence":
            return ("doc.on.doc", "Evidence selected", Theme.green)
        case "model-verify":
            return ("checkmark.seal", "Verify answer", Theme.accent)
        case "gap-plan":
            return ("scope", "Research gap", Theme.orange)
        case "re-research":
            return ("arrow.clockwise.circle", "Follow-up research", Theme.accent)
        case "repair":
            return ("wand.and.rays", "Repair answer", Theme.accent)
        default:
            return ("circle", event.phase.capitalized, Theme.secondaryLabel)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: appearance.icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(appearance.color)
                .frame(width: 16, height: 16)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(appearance.label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.color)
                    if let urlString = event.url, let url = URL(string: urlString) {
                        Link(destination: url) {
                            HStack(spacing: 2) {
                                Text(url.host?.replacingOccurrences(of: "www.", with: "") ?? urlString)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Theme.accent)
                        }
                    }
                }
                if !event.detail.isEmpty {
                    Text(event.detail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(event.phase == "thought" ? Theme.secondaryLabel : Theme.label)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }
}



// MARK: - Sources

struct SourcesSection: View {
    let sources: [SourceReference]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sources")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.tertiaryLabel)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(sources) { source in
                        Link(destination: source.url) {
                            HStack(spacing: 5) {
                                Image(systemName: "globe")
                                    .font(.system(size: 10, weight: .medium))
                                Text(source.domain)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Theme.secondaryLabel)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Theme.fill)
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

struct NoticeRow: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage
    let notice: String
    let kind: NoticeKind

    private var tint: Color {
        switch kind {
        case .error: return Theme.red
        case .warning, .contextFull: return Theme.orange
        case .info, .compaction: return Theme.secondaryLabel
        }
    }

    private var iconName: String {
        switch kind {
        case .error: return "exclamationmark.circle"
        case .warning, .contextFull: return "exclamationmark.triangle"
        case .info, .compaction: return "info.circle"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: iconName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tint)
                    .padding(.top, 1)
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }

            if kind == .contextFull && app.canCompactCurrentChat && !app.isBusy {
                HStack(spacing: 8) {
                    Button("Compact into memory") {
                        app.compactCurrentChat()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(Theme.accent)

                    Button("New chat") {
                        app.newChat()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(Theme.secondaryLabel)
                }
                .padding(.leading, 21)
            } else if message.role == .assistant,
                      message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      (kind == .error || kind == .warning),
                      !app.isBusy {
                Button("Try again") {
                    app.retryTurn(messageID: message.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Theme.accent)
                .padding(.leading, 21)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(kind == .info ? Color.clear : tint.opacity(0.08))
        )
    }
}

// MARK: - Compaction

struct CompactionNoticeRow: View {
    let message: ChatMessage

    @State private var showMemory = false

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(Theme.separator.opacity(0.5))
                    .frame(height: 0.5)
                Label("Context compacted", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.tertiaryLabel)
                    .fixedSize()
                Rectangle()
                    .fill(Theme.separator.opacity(0.5))
                    .frame(height: 0.5)
            }

            if !message.thinking.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { showMemory.toggle() }
                } label: {
                    Text(showMemory ? "Hide memory" : "Show memory")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)

                if showMemory {
                    Text(message.thinking)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.secondaryLabel)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Theme.secondaryBackground)
                        )
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct CompactionProgressRow: View {
    let status: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(Theme.secondaryLabel)
            Text(status)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryLabel)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}
