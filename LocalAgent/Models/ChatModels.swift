import Foundation
import Observation

// MARK: - Chat transcript models

enum ChatRole: String, Codable, Hashable, Sendable {
    case user
    case assistant
    case notice
}

enum NoticeKind: String, Codable, Hashable, Sendable {
    case info
    case warning
    case error
    case contextFull
    case compaction
}

enum ToolActivityStatus: String, Codable, Hashable, Sendable {
    case running
    case succeeded
    case failed
}

struct SourceReference: Codable, Hashable, Identifiable, Sendable {
    let title: String
    let url: URL
    let domain: String
    let snippet: String?
    /// Legacy citation number preserved for older saved transcripts; current
    /// opencode tools do not assign citation numbers.
    let number: Int?

    var id: String { url.absoluteString }

    init(title: String, url: URL, snippet: String? = nil, number: Int? = nil) {
        self.title = title
        self.url = url
        self.domain = url.host?.replacingOccurrences(of: "www.", with: "") ?? url.absoluteString
        self.snippet = snippet
        self.number = number
    }

    private enum CodingKeys: String, CodingKey {
        case title, url, domain, snippet, number
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        url = try container.decode(URL.self, forKey: .url)
        let decodedDomain = try container.decodeIfPresent(String.self, forKey: .domain)
        domain = decodedDomain ?? url.host?.replacingOccurrences(of: "www.", with: "") ?? url.absoluteString
        snippet = try container.decodeIfPresent(String.self, forKey: .snippet)
        number = try container.decodeIfPresent(Int.self, forKey: .number)
    }
}

struct ToolActivity: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let toolName: String
    let displayName: String
    let iconName: String
    /// The query, URL or other human-readable argument summary.
    let detail: String
    var status: ToolActivityStatus
    var resultSummary: String?
    var resultPreview: String?
    var researchTrace: [ResearchTraceEvent]?
    var sources: [SourceReference]
    let startedAt: Date
    var finishedAt: Date?
    var duration: Double?

    init(
        id: UUID = UUID(),
        toolName: String,
        displayName: String,
        iconName: String,
        detail: String,
        status: ToolActivityStatus = .running,
        resultSummary: String? = nil,
        resultPreview: String? = nil,
        researchTrace: [ResearchTraceEvent]? = nil,
        sources: [SourceReference] = [],
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        duration: Double? = nil
    ) {
        self.id = id
        self.toolName = toolName
        self.displayName = displayName
        self.iconName = iconName
        self.detail = detail
        self.status = status
        self.resultSummary = resultSummary
        self.resultPreview = resultPreview
        self.researchTrace = researchTrace
        self.sources = sources
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.duration = duration
    }
}

struct MessageStats: Codable, Hashable, Sendable {
    var tokensPerSecond: Double?
    var timeToFirstToken: Double?
    var totalDuration: Double?
    var completionTokens: Int?
}

enum MessagePartKind: String, Codable, Hashable, Sendable {
    case text
    case thinking
    case tool
}

/// Ordered render part within an assistant message, mirroring opencode's
/// message parts so reasoning, tool calls and text stay interleaved as emitted.
struct MessagePart: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    var kind: MessagePartKind
    var text: String
    var toolActivityID: UUID?

    init(
        id: UUID = UUID(),
        kind: MessagePartKind,
        text: String = "",
        toolActivityID: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.toolActivityID = toolActivityID
    }
}

struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let role: ChatRole
    var text: String
    /// Reasoning ("thought" channel) for assistant messages, or the memory note
    /// for a compaction notice.
    var thinking: String
    var toolActivities: [ToolActivity]
    var parts: [MessagePart]?
    var sources: [SourceReference]
    let createdAt: Date
    var isStreaming: Bool
    var isError: Bool
    var notice: String?
    var noticeKind: NoticeKind?
    var finishReason: String?
    var stats: MessageStats?

    init(
        id: UUID = UUID(),
        role: ChatRole,
        text: String = "",
        thinking: String = "",
        toolActivities: [ToolActivity] = [],
        parts: [MessagePart]? = nil,
        sources: [SourceReference] = [],
        createdAt: Date = Date(),
        isStreaming: Bool = false,
        isError: Bool = false,
        notice: String? = nil,
        noticeKind: NoticeKind? = nil,
        finishReason: String? = nil,
        stats: MessageStats? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.thinking = thinking
        self.toolActivities = toolActivities
        self.parts = parts
        self.sources = sources
        self.createdAt = createdAt
        self.isStreaming = isStreaming
        self.isError = isError
        self.notice = notice
        self.noticeKind = noticeKind
        self.finishReason = finishReason
        self.stats = stats
    }

    static func user(_ text: String) -> ChatMessage {
        ChatMessage(role: .user, text: text)
    }

    static func assistantPlaceholder(id: UUID = UUID()) -> ChatMessage {
        ChatMessage(id: id, role: .assistant, isStreaming: true)
    }

    static func compactionNotice(summary: String) -> ChatMessage {
        ChatMessage(
            role: .notice,
            text: "Earlier turns were condensed into a memory summary to free up context. The full transcript is still visible above.",
            thinking: summary,
            noticeKind: .compaction
        )
    }

    /// Merges newly discovered sources, keeping the first occurrence of each URL.
    mutating func mergeSources(_ incoming: [SourceReference]) {
        guard !incoming.isEmpty else { return }
        var seen = Set(sources.map { $0.url.absoluteString })
        for source in incoming where !seen.contains(source.url.absoluteString) {
            sources.append(source)
            seen.insert(source.url.absoluteString)
        }
    }

    mutating func appendThinkingDelta(_ delta: String) {
        thinking += delta
        if parts == nil { parts = [] }
        if let lastIndex = parts?.indices.last, parts?[lastIndex].kind == .thinking {
            parts?[lastIndex].text += delta
        } else {
            parts?.append(MessagePart(kind: .thinking, text: delta))
        }
    }

    mutating func appendTextDelta(_ delta: String) {
        text += delta
        if parts == nil { parts = [] }
        if let lastIndex = parts?.indices.last, parts?[lastIndex].kind == .text {
            parts?[lastIndex].text += delta
        } else {
            parts?.append(MessagePart(kind: .text, text: delta))
        }
    }

    mutating func upsertToolActivity(_ activity: ToolActivity) {
        if let index = toolActivities.firstIndex(where: { $0.id == activity.id }) {
            toolActivities[index] = activity
        } else {
            toolActivities.append(activity)
            if parts == nil { parts = [] }
            parts?.append(MessagePart(kind: .tool, toolActivityID: activity.id))
        }
        mergeSources(activity.sources)
    }
}

struct ChatSession: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    /// Set when the user pins the chat. Optional so older chat files decode.
    var pinnedAt: Date?
    var messages: [ChatMessage]
    /// Last measured KV-cache token count for this chat (valid for `lastModelID`).
    var contextTokens: Int
    var lastModelID: String?
    /// A compact summary that replaces messages before `compactedThroughCount`
    /// when the native conversation is rebuilt. Recent turns after this index
    /// remain in the transcript as raw context.
    var memorySummary: String?
    var compactedThroughCount: Int
    var memoryUpdatedAt: Date?
    /// Latest completed research state for this chat. Persisted with the chat so
    /// follow-ups can resolve pronouns/entities and reuse the citation map even
    /// after relaunching the app.
    var researchState: ResearchResult?

    init(
        id: UUID = UUID(),
        title: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        pinnedAt: Date? = nil,
        messages: [ChatMessage] = [],
        contextTokens: Int = 0,
        lastModelID: String? = nil,
        memorySummary: String? = nil,
        compactedThroughCount: Int = 0,
        memoryUpdatedAt: Date? = nil,
        researchState: ResearchResult? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.pinnedAt = pinnedAt
        self.messages = messages
        self.contextTokens = contextTokens
        self.lastModelID = lastModelID
        self.memorySummary = memorySummary
        self.compactedThroughCount = compactedThroughCount
        self.memoryUpdatedAt = memoryUpdatedAt
        self.researchState = researchState
    }

    var isPinned: Bool { pinnedAt != nil }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "New chat" : trimmed
    }

    var previewText: String {
        guard let last = messages.last(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return "No messages yet"
        }
        let prefix = last.role == .user ? "You: " : ""
        let singleLine = last.text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix + String(singleLine.prefix(110))
    }

    var hasVisibleConversation: Bool {
        messages.contains { $0.role == .user || ($0.role == .assistant && !$0.text.isEmpty) }
    }

    static func makeTitle(from prompt: String) -> String {
        var cleaned = prompt
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = cleaned.first, first.isPunctuation || first.isWhitespace {
            cleaned.removeFirst()
        }
        guard !cleaned.isEmpty else { return "New chat" }
        if cleaned.count <= 46 { return cleaned }
        let prefix = cleaned.prefix(46)
        if let lastSpace = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: lastSpace) > 24 {
            return String(prefix[..<lastSpace]).trimmingCharacters(in: .whitespaces) + "…"
        }
        return String(prefix).trimmingCharacters(in: .whitespaces) + "…"
    }
}

// MARK: - Chat persistence

@MainActor
@Observable
final class ChatStore {
    var chats: [ChatSession] = []
    var currentChatID: UUID?
    /// Explicit observable revision bumped on every transcript mutation so
    /// views always refresh for streaming updates inside nested arrays.
    var revision: Int = 0

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? ModelStorage.chatStoreURL
        load()
        // Always launch into a fresh conversation, like ChatGPT or Gemini.
        // Saved conversations remain available from Chat history.
        chats.removeAll { $0.messages.isEmpty }
        let draft = ChatSession()
        chats.insert(draft, at: 0)
        currentChatID = draft.id
    }

    /// Saved conversations with at least one message: pinned chats first, then
    /// newest first. The empty draft chat is never listed in history.
    var sortedChats: [ChatSession] {
        chats.filter { !$0.messages.isEmpty }.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned
            }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    var currentChat: ChatSession? {
        guard let id = currentChatID else { return nil }
        return chats.first { $0.id == id }
    }

    var currentIndex: Int? {
        guard let id = currentChatID else { return nil }
        return chats.firstIndex { $0.id == id }
    }

    // MARK: Loading & saving

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([ChatSession].self, from: data) else { return }
        let now = Date()
        chats = decoded.map { chat in
            var normalized = chat
            for index in normalized.messages.indices {
                let wasStreaming = normalized.messages[index].isStreaming
                normalized.messages[index].isStreaming = false
                let message = normalized.messages[index]
                let hasNoText = message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let isEmptyAssistant = message.role == .assistant
                    && hasNoText
                    && message.thinking.isEmpty
                    && message.toolActivities.isEmpty
                if message.role == .assistant, message.notice == nil, (wasStreaming || isEmptyAssistant) {
                    normalized.messages[index].isError = hasNoText
                    if hasNoText {
                        normalized.messages[index].notice = "This response was interrupted."
                    } else {
                        normalized.messages[index].notice = "This response was interrupted before it finished."
                    }
                    normalized.messages[index].noticeKind = .warning
                }
                for toolIndex in normalized.messages[index].toolActivities.indices
                where normalized.messages[index].toolActivities[toolIndex].status == .running {
                    normalized.messages[index].toolActivities[toolIndex].status = .failed
                    normalized.messages[index].toolActivities[toolIndex].resultSummary = "Interrupted"
                }
            }
            if normalized.compactedThroughCount > normalized.messages.count {
                normalized.compactedThroughCount = 0
                normalized.memorySummary = nil
            }
            if normalized.updatedAt > now { normalized.updatedAt = now }
            return normalized
        }.filter { !$0.messages.isEmpty }
        currentChatID = nil
    }

    func scheduleSave() {
        // Coalesce streaming mutations instead of cancelling and recreating a
        // save task on every token.
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self else { return }
            guard !Task.isCancelled else {
                self.saveTask = nil
                return
            }
            self.saveTask = nil
            self.saveNow()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]
        // Empty draft chats are transient and are not written to disk.
        let persistable = chats.filter { !$0.messages.isEmpty }
        guard let data = try? encoder.encode(persistable) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: Mutations

    @discardableResult
    func createNewChat() -> ChatSession {
        if let current = currentChat, current.messages.isEmpty {
            return current
        }
        // Drop any unused draft before creating a fresh one.
        chats.removeAll { $0.messages.isEmpty }
        let chat = ChatSession()
        chats.insert(chat, at: 0)
        currentChatID = chat.id
        revision &+= 1
        saveNow()
        return chat
    }

    func selectChat(_ id: UUID) {
        guard chats.contains(where: { $0.id == id }) else { return }
        currentChatID = id
        revision &+= 1
    }

    func setTitle(_ title: String, for id: UUID) {
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[index].title = title
        chats[index].updatedAt = Date()
        revision &+= 1
    }

    func renameChat(_ title: String, for id: UUID) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[index].title = trimmed
        revision &+= 1
        saveNow()
    }

    func togglePin(_ id: UUID) {
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[index].pinnedAt = chats[index].pinnedAt == nil ? Date() : nil
        revision &+= 1
        saveNow()
    }

    func appendMessages(_ messages: [ChatMessage], to id: UUID) {
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[index].messages.append(contentsOf: messages)
        chats[index].updatedAt = Date()
        revision &+= 1
    }

    func updateMessage(chatID: UUID, messageID: UUID, _ body: (inout ChatMessage) -> Void) {
        guard let chatIndex = chats.firstIndex(where: { $0.id == chatID }),
              let messageIndex = chats[chatIndex].messages.firstIndex(where: { $0.id == messageID })
        else { return }
        body(&chats[chatIndex].messages[messageIndex])
        chats[chatIndex].updatedAt = Date()
        revision &+= 1
        scheduleSave()
    }

    func mutateChat(_ id: UUID, _ body: (inout ChatSession) -> Void) {
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
        body(&chats[index])
        revision &+= 1
    }

    func removeMessages(chatID: UUID, ids: Set<UUID>) {
        guard let chatIndex = chats.firstIndex(where: { $0.id == chatID }) else { return }
        chats[chatIndex].messages.removeAll { ids.contains($0.id) }
        chats[chatIndex].updatedAt = Date()
        revision &+= 1
        scheduleSave()
    }

    /// Removes a user message and everything after it so the message can be
    /// edited and regenerated. If the removed range was covered by the chat's
    /// memory summary, the summary is cleared too.
    @discardableResult
    func truncateFromMessage(chatID: UUID, messageID: UUID) -> Bool {
        guard let chatIndex = chats.firstIndex(where: { $0.id == chatID }),
              let messageIndex = chats[chatIndex].messages.firstIndex(where: { $0.id == messageID }),
              chats[chatIndex].messages[messageIndex].role == .user else { return false }
        var chat = chats[chatIndex]
        if chat.compactedThroughCount > messageIndex {
            chat.compactedThroughCount = 0
            chat.memorySummary = nil
            chat.memoryUpdatedAt = nil
        }
        chat.messages.removeSubrange(messageIndex...)
        chat.contextTokens = 0
        chat.updatedAt = Date()
        chats[chatIndex] = chat
        revision &+= 1
        saveNow()
        return true
    }

    /// Deletes a chat. Returns true when the active conversation changed (so the
    /// native engine conversation should be reset).
    @discardableResult
    func deleteChat(_ id: UUID) -> Bool {
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return false }
        let wasCurrent = currentChatID == id
        chats.remove(at: index)
        var needsFreshDraft = wasCurrent
        if currentChat == nil { needsFreshDraft = true }
        if needsFreshDraft {
            chats.removeAll { $0.messages.isEmpty }
            let draft = ChatSession()
            chats.insert(draft, at: 0)
            currentChatID = draft.id
        }
        revision &+= 1
        saveNow()
        return needsFreshDraft
    }

    @discardableResult
    func deleteAllChats() -> ChatSession {
        let chat = ChatSession()
        chats = [chat]
        currentChatID = chat.id
        revision &+= 1
        saveNow()
        return chat
    }

    func removeIncompletePlaceholders(chatID: UUID) {
        guard let index = chats.firstIndex(where: { $0.id == chatID }) else { return }
        chats[index].messages.removeAll {
            $0.role == .assistant && $0.isError && $0.text.isEmpty && $0.toolActivities.isEmpty
        }
        revision &+= 1
        scheduleSave()
    }
}
