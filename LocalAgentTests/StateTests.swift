import XCTest
import LiteRTLM
@testable import LocalAgent

final class StateTests: XCTestCase {
    @MainActor
    func testChatStoreRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAgentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("chats.json")

        let store = ChatStore(fileURL: fileURL)
        let chatID = store.currentChat!.id
        store.setTitle("Kyoto planning", for: chatID)
        store.appendMessages([.user("Plan a trip to Kyoto"), .assistantPlaceholder()], to: chatID)
        let placeholderID = store.currentChat!.messages[1].id
        store.updateMessage(chatID: chatID, messageID: placeholderID) { message in
            message.text = "Day 1: Fushimi Inari."
            message.thinking = "The user wants a short plan."
            message.isStreaming = false
            message.toolActivities = [
                ToolActivity(toolName: "web_search", displayName: "Web search", iconName: "magnifyingglass", detail: "Kyoto in December", status: .succeeded, resultSummary: "3 results")
            ]
            message.sources = [SourceReference(title: "Kyoto Guide", url: URL(string: "https://example.com/kyoto")!)]
        }
        store.saveNow()

        let reloaded = ChatStore(fileURL: fileURL)
        // Launching the app starts a fresh draft, never the previous conversation.
        XCTAssertEqual(reloaded.currentChat?.messages.count, 0)
        XCTAssertNotEqual(reloaded.currentChat?.id, chatID)
        XCTAssertEqual(reloaded.sortedChats.count, 1)

        let saved = reloaded.chats.first(where: { $0.id == chatID })
        XCTAssertEqual(saved?.title, "Kyoto planning")
        XCTAssertEqual(saved?.messages.count, 2)
        XCTAssertEqual(saved?.messages.last?.text, "Day 1: Fushimi Inari.")
        XCTAssertEqual(saved?.messages.last?.isStreaming, false)
        XCTAssertEqual(saved?.messages.last?.toolActivities.first?.status, .succeeded)
        XCTAssertEqual(saved?.messages.last?.sources.first?.domain, "example.com")
    }

    @MainActor
    func testChatPersistsResearchState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAgentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("chats.json")

        let store = ChatStore(fileURL: fileURL)
        let chatID = store.currentChat!.id
        store.appendMessages([.user("Compare phones"), .assistantPlaceholder()], to: chatID)
        let research = ResearchResult(
            query: "iPhone 18 Pro vs Galaxy S26 Ultra",
            entities: ["iPhone 18 Pro", "Galaxy S26 Ultra"],
            searches: ["iPhone 18 Pro specs"],
            aspects: ["specs"],
            highlights: [ResearchHighlight(aspect: "specs", sourceNumber: 1, text: "A19 Pro chip")],
            sources: [ResearchSource(number: 1, title: "Specs", url: "https://example.com/specs", domain: "example.com", published: "2026-01-01", passages: ["A19 Pro chip"])],
            evidenceCharacters: 10,
            trace: [ResearchTraceEvent(timestamp: Date(), phase: "plan", detail: "Planned 1 query")]
        )
        store.mutateChat(chatID) { $0.researchState = research }
        store.saveNow()

        let reloaded = ChatStore(fileURL: fileURL)
        let saved = reloaded.sortedChats.first { $0.id == chatID }
        XCTAssertEqual(saved?.researchState?.entities, ["iPhone 18 Pro", "Galaxy S26 Ultra"])
        XCTAssertEqual(saved?.researchState?.sources.first?.number, 1)
        XCTAssertEqual(saved?.researchState?.trace.first?.phase, "plan")
    }

    @MainActor
    func testInterruptedPlaceholderIsMarkedOnLoad() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAgentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("chats.json")

        let store = ChatStore(fileURL: fileURL)
        let chatID = store.currentChat!.id
        store.appendMessages([.user("Hello"), .assistantPlaceholder()], to: chatID)
        store.saveNow()

        let reloaded = ChatStore(fileURL: fileURL)
        let last = reloaded.chats.first(where: { $0.id == chatID })?.messages.last
        XCTAssertEqual(last?.isStreaming, false)
        XCTAssertEqual(last?.isError, true)
        XCTAssertEqual(last?.notice, "This response was interrupted.")
        XCTAssertEqual(last?.noticeKind, .warning)
        XCTAssertEqual(reloaded.currentChat?.messages.count, 0)
    }

    @MainActor
    func testLaunchAlwaysStartsFreshDraftAndHidesItFromHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAgentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("chats.json")

        let store = ChatStore(fileURL: fileURL)
        let firstID = store.currentChat!.id
        store.setTitle("First chat", for: firstID)
        store.appendMessages([.user("Hello"), .assistantPlaceholder()], to: firstID)
        store.saveNow()

        let draft = store.createNewChat()
        XCTAssertNotEqual(draft.id, firstID)
        XCTAssertTrue(draft.messages.isEmpty)
        XCTAssertEqual(store.currentChat?.id, draft.id)
        XCTAssertEqual(store.sortedChats.map { $0.id }, [firstID])

        // An untouched draft is not persisted.
        let reloaded = ChatStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.currentChat?.messages.count, 0)
        XCTAssertNotEqual(reloaded.currentChat?.id, firstID)
        XCTAssertNotEqual(reloaded.currentChat?.id, draft.id)
        XCTAssertEqual(reloaded.sortedChats.map { $0.id }, [firstID])
        XCTAssertEqual(reloaded.chats.filter { $0.messages.isEmpty }.count, 1)
    }

    @MainActor
    func testDeletingCurrentChatStartsFreshDraftAndKeepsOtherHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAgentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("chats.json")

        let store = ChatStore(fileURL: fileURL)
        let firstID = store.currentChat!.id
        store.setTitle("First", for: firstID)
        store.appendMessages([.user("Question one")], to: firstID)
        store.saveNow()

        let second = store.createNewChat()
        store.setTitle("Second", for: second.id)
        store.appendMessages([.user("Question two")], to: second.id)
        store.saveNow()
        XCTAssertEqual(store.currentChat?.id, second.id)
        XCTAssertEqual(store.sortedChats.map { $0.id }, [second.id, firstID])

        let changed = store.deleteChat(second.id)
        XCTAssertTrue(changed)
        XCTAssertEqual(store.sortedChats.map { $0.id }, [firstID])
        XCTAssertEqual(store.currentChat?.messages.count, 0)
        XCTAssertNotEqual(store.currentChat?.id, firstID)
        XCTAssertNotEqual(store.currentChat?.id, second.id)

        let draftID = store.currentChat!.id
        let changedAgain = store.deleteChat(firstID)
        XCTAssertFalse(changedAgain)
        XCTAssertEqual(store.currentChat?.id, draftID)
        XCTAssertTrue(store.sortedChats.isEmpty)

        let reloaded = ChatStore(fileURL: fileURL)
        XCTAssertTrue(reloaded.sortedChats.isEmpty)
        XCTAssertEqual(reloaded.currentChat?.messages.count, 0)
    }

    @MainActor
    func testTruncatingForEditRemovesLaterTurnsAndCoveredMemory() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAgentTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChatStore(fileURL: directory.appendingPathComponent("chats.json"))
        let chatID = store.currentChat!.id
        let firstUser = ChatMessage.user("First")
        let firstAnswer = ChatMessage(role: .assistant, text: "First answer")
        let secondUser = ChatMessage.user("Second")
        let secondAnswer = ChatMessage(role: .assistant, text: "Second answer")
        store.appendMessages([firstUser, firstAnswer, secondUser, secondAnswer], to: chatID)
        store.mutateChat(chatID) { chat in
            chat.memorySummary = "Earlier memory"
            chat.compactedThroughCount = 2
            chat.contextTokens = 512
        }

        XCTAssertTrue(store.truncateFromMessage(chatID: chatID, messageID: secondUser.id))
        XCTAssertEqual(store.currentChat?.messages.map(\.id), [firstUser.id, firstAnswer.id])
        XCTAssertEqual(store.currentChat?.memorySummary, "Earlier memory")
        XCTAssertEqual(store.currentChat?.compactedThroughCount, 2)
        XCTAssertEqual(store.currentChat?.contextTokens, 0)
        XCTAssertFalse(store.truncateFromMessage(chatID: chatID, messageID: firstAnswer.id))

        XCTAssertTrue(store.truncateFromMessage(chatID: chatID, messageID: firstUser.id))
        XCTAssertTrue(store.currentChat?.messages.isEmpty ?? false)
        XCTAssertNil(store.currentChat?.memorySummary)
        XCTAssertEqual(store.currentChat?.compactedThroughCount, 0)
    }

    @MainActor
    func testToolsAreGatedByModelAndRuntimeCapabilities() {
        XCTAssertTrue(LLMEngine.toolsEnabled(
            agentModeEnabled: true,
            modelSupportsTools: true,
            runtimeSupportsTools: true
        ))
        XCTAssertFalse(LLMEngine.toolsEnabled(
            agentModeEnabled: false,
            modelSupportsTools: true,
            runtimeSupportsTools: true
        ))
        XCTAssertFalse(LLMEngine.toolsEnabled(
            agentModeEnabled: true,
            modelSupportsTools: false,
            runtimeSupportsTools: true
        ))
        XCTAssertFalse(LLMEngine.toolsEnabled(
            agentModeEnabled: true,
            modelSupportsTools: true,
            runtimeSupportsTools: false
        ))
    }

    @MainActor
    func testContextEstimateAndToolBudgetIncludeHistoryAndTools() {
        var chat = ChatSession()
        chat.messages = [
            ChatMessage.user("Hello world"),
            ChatMessage(role: .assistant, text: "Answer")
        ]
        let base = LLMEngine.estimatedContextTokens(systemPrompt: "", chat: chat, toolDefinitions: [])
        let withPrompt = LLMEngine.estimatedContextTokens(
            systemPrompt: String(repeating: "system instructions ", count: 20),
            chat: chat,
            toolDefinitions: []
        )
        let withTools = LLMEngine.estimatedContextTokens(
            systemPrompt: "",
            chat: chat,
            toolDefinitions: [String(repeating: "tool schema ", count: 20)]
        )
        XCTAssertGreaterThan(withPrompt, base)
        XCTAssertGreaterThan(withTools, base)

        var runtime = PerModelSettings.defaults(for: ModelCatalog.model(withID: "gemma-4-e2b")!)
        runtime.maxOutputTokens = 2048
        runtime.thinkingEnabled = true
        runtime.thinkingBudget = 1024
        let small = LLMEngine.toolResultCharacterBudget(
            contextLimit: 4096,
            baseContextTokens: 1000,
            promptTokens: 100,
            runtime: runtime
        )
        let large = LLMEngine.toolResultCharacterBudget(
            contextLimit: 16384,
            baseContextTokens: 2000,
            promptTokens: 100,
            runtime: runtime
        )
        XCTAssertLessThan(small, large)
        XCTAssertGreaterThanOrEqual(small, 3000)
        XCTAssertLessThanOrEqual(large, 30000)

        var chat = ChatSession()
        chat.messages = [
            ChatMessage.user("Compare the iPhone 15 and iPhone 16 base models"),
            ChatMessage(role: .assistant, text: "I could not fetch the specs yet.")
        ]
        let focus = LLMEngine.focusQuery(for: chat, prompt: "just their specifications")
        XCTAssertTrue(focus.contains("iPhone 15"))
        XCTAssertTrue(focus.contains("just their specifications"))
    }

    @MainActor
    func testBoundedToolResponseTrimsContentAndHandlesExhaustedBudget() {
        let response: [String: Any] = [
            "title": "Page",
            "content": String(repeating: "a", count: 1200)
        ]
        let bounded = LLMEngine.boundedToolResponse(response, maxCharacters: 300) as? [String: Any]
        let content = bounded?["content"] as? String ?? ""
        XCTAssertTrue(content.contains("tool budget"))
        XCTAssertLessThan(content.count, 1200)

        let exhausted = LLMEngine.boundedToolResponse(response, maxCharacters: 0) as? [String: Any]
        XCTAssertNotNil(exhausted?["error"])
    }

    @MainActor
    func testSeededSourceNumbersKeepExistingNumbersAndContinueMonotonically() {
        let first = URL(string: "https://example.com/a")!
        let second = URL(string: "https://example.com/b")!
        var chat = ChatSession()
        chat.messages = [
            ChatMessage(
                role: .assistant,
                text: "Answer",
                sources: [SourceReference(title: "A", url: first, number: 2)]
            )
        ]
        let seeded = LLMEngine.seededSourceNumbers(from: chat)
        XCTAssertEqual(seeded[first.absoluteString], 2)

        let box = ToolConfigBox(config: ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: ""))
        box.resetSourceNumbers(seeded)
        XCTAssertEqual(box.sourceNumber(for: first.absoluteString), 2)
        XCTAssertEqual(box.sourceNumber(for: second.absoluteString), 3)
    }

    @MainActor
    func testCompactionBoundaryKeepsRecentTurnsRaw() {
        let messages = [
            ChatMessage(role: .user, text: "Q1"),
            ChatMessage(role: .assistant, text: "A1"),
            ChatMessage(role: .user, text: "Q2"),
            ChatMessage(role: .assistant, text: "A2"),
            ChatMessage(role: .user, text: "Q3"),
            ChatMessage(role: .assistant, text: "A3")
        ]
        XCTAssertEqual(AppModel.compactionBoundary(in: messages, from: 0), 2)
        XCTAssertEqual(AppModel.compactionBoundary(in: messages, from: 0, keepingRecentTurns: 1), 4)
        XCTAssertEqual(AppModel.compactionBoundary(in: Array(messages.prefix(2)), from: 0), 0)
        let withNotice = messages + [ChatMessage.compactionNotice(summary: "Memory")]
        XCTAssertEqual(AppModel.compactionBoundary(in: withNotice, from: 2), 4)
    }

    func testModelEffortMapsOutputAndThinking() {
        let e2b = ModelCatalog.model(withID: "gemma-4-e2b")!
        var settings = PerModelSettings.defaults(for: e2b)
        XCTAssertEqual(ModelEffort.current(for: settings, supportsThinking: true), .medium)

        ModelEffort.low.apply(to: &settings, supportsThinking: true)
        XCTAssertEqual(settings.maxOutputTokens, 1024)
        XCTAssertFalse(settings.thinkingEnabled)
        XCTAssertEqual(settings.thinkingBudget, 512)
        XCTAssertEqual(ModelEffort.current(for: settings, supportsThinking: true), .low)

        ModelEffort.medium.apply(to: &settings, supportsThinking: true)
        XCTAssertEqual(settings.maxOutputTokens, 2048)
        XCTAssertTrue(settings.thinkingEnabled)
        XCTAssertEqual(settings.thinkingBudget, 1024)
        XCTAssertEqual(ModelEffort.current(for: settings, supportsThinking: true), .medium)

        ModelEffort.high.apply(to: &settings, supportsThinking: true)
        XCTAssertEqual(settings.maxOutputTokens, 4096)
        XCTAssertTrue(settings.thinkingEnabled)
        XCTAssertEqual(settings.thinkingBudget, 4096)
        XCTAssertEqual(ModelEffort.current(for: settings, supportsThinking: true), .high)

        ModelEffort.high.apply(to: &settings, supportsThinking: false)
        XCTAssertEqual(settings.maxOutputTokens, 4096)
        XCTAssertFalse(settings.thinkingEnabled)
        XCTAssertEqual(ModelEffort.current(for: settings, supportsThinking: false), .high)
    }

    @MainActor
    func testPinningAndRenamingChatsSortAndPersist() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAgentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("chats.json")

        let store = ChatStore(fileURL: fileURL)
        let firstID = store.currentChat!.id
        store.setTitle("First chat", for: firstID)
        store.appendMessages([.user("Question one")], to: firstID)
        store.saveNow()

        let second = store.createNewChat()
        store.setTitle("Second chat", for: second.id)
        store.appendMessages([.user("Question two")], to: second.id)
        store.saveNow()
        XCTAssertEqual(store.sortedChats.map { $0.id }, [second.id, firstID])

        store.togglePin(firstID)
        XCTAssertTrue(store.chats.first { $0.id == firstID }?.isPinned ?? false)
        XCTAssertEqual(store.sortedChats.map { $0.id }, [firstID, second.id])

        store.renameChat("Renamed chat", for: firstID)
        XCTAssertEqual(store.chats.first { $0.id == firstID }?.title, "Renamed chat")

        let reloaded = ChatStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.sortedChats.map { $0.id }, [firstID, second.id])
        XCTAssertEqual(reloaded.sortedChats.first?.title, "Renamed chat")
        XCTAssertEqual(reloaded.sortedChats.first?.isPinned, true)

        reloaded.togglePin(firstID)
        XCTAssertEqual(reloaded.sortedChats.map { $0.id }, [second.id, firstID])
    }

    @MainActor
    func testRemoveMessagesForRetry() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAgentTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChatStore(fileURL: directory.appendingPathComponent("chats.json"))
        let chatID = store.currentChat!.id
        let firstUser = ChatMessage.user("First")
        let firstAnswer = ChatMessage(role: .assistant, text: "Answer")
        let failedPrompt = ChatMessage.user("Retry me")
        let failedPlaceholder = ChatMessage.assistantPlaceholder()
        store.appendMessages([firstUser, firstAnswer, failedPrompt, failedPlaceholder], to: chatID)
        store.removeMessages(chatID: chatID, ids: [failedPrompt.id, failedPlaceholder.id])
        XCTAssertEqual(store.currentChat?.messages.count, 2)
        XCTAssertEqual(store.currentChat?.messages.map { $0.id }, [firstUser.id, firstAnswer.id])
    }

    @MainActor
    func testSettingsPersistenceAndPerModelIsolation() {
        let suiteName = "LocalAgentTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let e2b = ModelCatalog.model(withID: "gemma-4-e2b")!
        let qwen = ModelCatalog.model(withID: "qwen3-0.6b")!
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.selectedModelID, "gemma-4-e2b")
        XCTAssertEqual(settings.settings(for: e2b).contextTokens, 16_384)
        XCTAssertTrue(settings.settings(for: e2b).thinkingEnabled)

        settings.selectedModelID = "qwen3-0.6b"
        settings.updateSettings(for: qwen) { value in
            value.contextTokens = 8_192
            value.temperature = 0.35
            value.thinkingEnabled = false
            value.backendPreference = .cpu
            value.maxOutputTokens = 4096
        }
        settings.updateSettings(for: e2b) { value in
            value.contextTokens = 32_768
            value.topP = 0.8
        }
        settings.agentModeEnabled = false
        settings.braveAPIKey = "test-key"
        settings.searchProvider = .brave
        settings.keepScreenOnWhileGenerating = true

        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.selectedModelID, "qwen3-0.6b")
        XCTAssertTrue(restored.keepScreenOnWhileGenerating)
        XCTAssertEqual(restored.settings(for: qwen).contextTokens, 8_192)
        XCTAssertEqual(restored.settings(for: qwen).temperature, 0.35, accuracy: 0.0001)
        XCTAssertFalse(restored.settings(for: qwen).thinkingEnabled)
        XCTAssertEqual(restored.settings(for: qwen).backendPreference, .cpu)
        XCTAssertEqual(restored.settings(for: qwen).maxOutputTokens, 4096)
        // The other model keeps its own values.
        XCTAssertEqual(restored.settings(for: e2b).contextTokens, 32_768)
        XCTAssertEqual(restored.settings(for: e2b).topP, 0.8, accuracy: 0.0001)
        XCTAssertEqual(restored.settings(for: e2b).temperature, 1.0, accuracy: 0.0001)
        XCTAssertEqual(restored.settings(for: e2b).topK, 64)
        XCTAssertTrue(restored.settings(for: e2b).thinkingEnabled)
        XCTAssertEqual(restored.settings(for: e2b).backendPreference, .auto)
        XCTAssertFalse(restored.agentModeEnabled)
        XCTAssertEqual(restored.braveAPIKey, "test-key")
        XCTAssertEqual(restored.searchProvider, .brave)

        restored.resetToDefaults()
        XCTAssertEqual(restored.selectedModelID, "gemma-4-e2b")
        XCTAssertEqual(restored.settings(for: qwen).contextTokens, 8_192)
        XCTAssertEqual(restored.settings(for: qwen).temperature, 0.7, accuracy: 0.0001)
        XCTAssertTrue(restored.settings(for: qwen).thinkingEnabled)
        XCTAssertTrue(restored.agentModeEnabled)
        XCTAssertEqual(restored.searchProvider, .duckDuckGo)
        XCTAssertEqual(restored.settings(for: e2b).temperature, 1.0, accuracy: 0.0001)
        XCTAssertEqual(restored.settings(for: e2b).topK, 64)
        XCTAssertFalse(restored.keepScreenOnWhileGenerating)
        XCTAssertTrue(restored.agentModeEnabled)
    }

    @MainActor
    func testAssistantMessagePartsInterleaveReasoningAndTools() {
        var message = ChatMessage.assistantPlaceholder()
        message.appendThinkingDelta("First thought ")
        message.appendThinkingDelta("continued.")
        let activity = ToolActivity(
            toolName: "websearch",
            displayName: "Web search",
            iconName: "magnifyingglass",
            detail: "Kyoto weather",
            status: .running
        )
        message.upsertToolActivity(activity)
        var finished = activity
        finished.status = .succeeded
        finished.resultSummary = "5 results"
        message.upsertToolActivity(finished)
        message.appendThinkingDelta("Need to verify the dates.")
        message.appendTextDelta("Kyoto ")
        message.appendTextDelta("in December is cool.")

        XCTAssertEqual(message.parts?.map(\.kind), [MessagePartKind.thinking, .tool, .thinking, .text])
        XCTAssertEqual(message.parts?.first?.text, "First thought continued.")
        XCTAssertEqual(message.parts?.last?.text, "Kyoto in December is cool.")
        XCTAssertEqual(message.toolActivities.count, 1)
        XCTAssertEqual(message.toolActivities.first?.status, .succeeded)
        XCTAssertEqual(message.toolActivities.first?.resultSummary, "5 results")
        XCTAssertEqual(message.thinking, "First thought continued.Need to verify the dates.")
        XCTAssertEqual(message.text, "Kyoto in December is cool.")
    }

    @MainActor
    func testMessagePartsPersistAndLegacyMessagesDecodeWithoutParts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAgentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("chats.json")

        let store = ChatStore(fileURL: fileURL)
        let chatID = store.currentChat!.id
        let messageID = UUID()
        store.appendMessages([.user("Hello"), ChatMessage(id: messageID, role: .assistant, isStreaming: true)], to: chatID)
        store.updateMessage(chatID: chatID, messageID: messageID) { message in
            message.appendThinkingDelta("Plan")
            message.upsertToolActivity(ToolActivity(
                toolName: "websearch",
                displayName: "Web search",
                iconName: "magnifyingglass",
                detail: "test",
                status: .succeeded,
                resultSummary: "1 result"
            ))
            message.appendTextDelta("Answer")
            message.isStreaming = false
        }
        store.saveNow()

        let reloaded = ChatStore(fileURL: fileURL)
        let saved = reloaded.chats.first(where: { $0.id == chatID })?.messages.last
        XCTAssertEqual(saved?.parts?.map(\.kind), [MessagePartKind.thinking, .tool, .text])
        XCTAssertEqual(saved?.parts?.first?.text, "Plan")
        XCTAssertEqual(saved?.parts?.last?.text, "Answer")

        // Older chat files have no `parts` key and must keep rendering via the
        // legacy thinking/toolActivities/text fallback.
        let legacy = ChatMessage(
            role: .assistant,
            text: "Legacy answer",
            thinking: "Legacy thought",
            toolActivities: [
                ToolActivity(
                    toolName: "websearch",
                    displayName: "Web search",
                    iconName: "magnifyingglass",
                    detail: "old",
                    status: .succeeded
                )
            ]
        )
        let data = try JSONEncoder().encode(legacy)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["parts"])
        object.removeValue(forKey: "parts")
        let stripped = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: stripped)
        XCTAssertNil(decoded.parts)
        XCTAssertEqual(decoded.text, "Legacy answer")
        XCTAssertEqual(decoded.toolActivities.count, 1)
    }

    func testRemovingXNNPackCachesOnlyDeletesWeightCacheFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LocalAgentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = directory.appendingPathComponent("Qwen_mixed_int4.xnnpack_cache")
        let keep = directory.appendingPathComponent("Qwen_mldrift_program_cache.bin")
        try Data(repeating: 1, count: 1024).write(to: cache)
        try Data(repeating: 2, count: 512).write(to: keep)

        let reclaimed = ModelStorage.removeXNNPackWeightCaches(in: directory)
        XCTAssertEqual(reclaimed, 1024)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
    }

    @MainActor
    func testStreamingTokenEstimateUsesStreamedBytes() {
        XCTAssertEqual(LLMEngine.estimatedTokens(streamedBytes: 0), 0)
        XCTAssertEqual(LLMEngine.estimatedTokens(streamedBytes: 16), 4)
        XCTAssertEqual(LLMEngine.estimatedTokens(streamedBytes: 80), 20)
        // Multibyte text counts its UTF-8 bytes rather than grapheme count.
        let text = "東京"
        XCTAssertEqual(LLMEngine.estimatedTokens(streamedBytes: text.utf8.count), 2)
    }

    @MainActor
    func testTemplatePrefixMismatchDetection() {
        let mismatch = "Invalid response from native layer: INTERNAL: The new rendered template string does not start with the previous rendered template string. old_string: ...\"cancelled\"... new_string: ..."
        XCTAssertTrue(LLMEngine.isTemplatePrefixMismatch(message: mismatch))
        XCTAssertTrue(LLMEngine.isTemplatePrefixMismatch(message: "The new rendered string is shorter than the previous rendered string."))
        XCTAssertFalse(LLMEngine.isTemplatePrefixMismatch(message: "Invalid response from native layer: CANCELLED: Task cancelled"))
        XCTAssertFalse(LLMEngine.isTemplatePrefixMismatch(message: "Context window is full"))
    }

    @MainActor
    func testReplayAssistantMessagePreservesToolCallHistory() {
        let call = ToolCall(name: "websearch", id: "call-1", arguments: ["query": "swift"])
        let message = LLMEngine.replayAssistantMessage(
            text: "Let me check.",
            channels: ["thought": "thinking", "empty": ""],
            toolCalls: [call]
        )
        XCTAssertEqual(message?.role, .model)
        XCTAssertEqual(message?.toString, "Let me check.")
        XCTAssertEqual(message?.channels, ["thought": "thinking"])
        XCTAssertEqual(message?.toolCalls.count, 1)
        XCTAssertEqual(message?.toolCalls.first?.name, "websearch")
        XCTAssertEqual(message?.toolCalls.first?.id, "call-1")
        XCTAssertNil(LLMEngine.replayAssistantMessage(text: "", channels: [:], toolCalls: []))
    }

    @MainActor
    func testOldGemmaSamplingDefaultsMigrateOnce() {
        let suiteName = "LocalAgentTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let e2b = ModelCatalog.model(withID: "gemma-4-e2b")!
        let qwen = ModelCatalog.model(withID: "qwen3-0.6b")!
        let oldGemma = PerModelSettings(
            backendPreference: .auto,
            contextTokens: 16_384,
            speculativeDecodingEnabled: true,
            thinkingEnabled: true,
            thinkingBudget: 1024,
            maxOutputTokens: 2048,
            temperature: 0.7,
            topP: 0.95,
            topK: 40
        )
        let customizedGemma = PerModelSettings(
            backendPreference: .auto,
            contextTokens: 8_192,
            speculativeDecodingEnabled: true,
            thinkingEnabled: true,
            thinkingBudget: 1024,
            maxOutputTokens: 2048,
            temperature: 0.4,
            topP: 0.95,
            topK: 40
        )
        func jsonObject<T: Encodable>(_ value: T) -> Any {
            let encoded = try! JSONEncoder().encode(value)
            return try! JSONSerialization.jsonObject(with: encoded)
        }
        let stored: [String: Any] = [
            "selectedModelID": "gemma-4-e2b",
            "autoLoadModel": true,
            "agentModeEnabled": true,
            "searchProvider": "duckDuckGo",
            "braveAPIKey": "",
            "tavilyAPIKey": "",
            "customSystemPrompt": "",
            "appearance": "system",
            "hapticsEnabled": true,
            "modelSettings": [
                "gemma-4-e2b": jsonObject(oldGemma),
                "gemma-4-e4b": jsonObject(customizedGemma)
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: stored)
        defaults.set(data, forKey: "localagent.settings.v1")

        let store = SettingsStore(defaults: defaults)
        // Untouched old defaults move to Gemma's recommended sampler.
        XCTAssertEqual(store.settings(for: e2b).temperature, 1.0, accuracy: 0.0001)
        XCTAssertEqual(store.settings(for: e2b).topK, 64)
        // Custom sampling choices are left alone.
        let e4b = ModelCatalog.model(withID: "gemma-4-e4b")!
        XCTAssertEqual(store.settings(for: e4b).temperature, 0.4, accuracy: 0.0001)
        XCTAssertEqual(store.settings(for: e4b).topK, 40)
        // Other model families keep their defaults.
        XCTAssertEqual(store.settings(for: qwen).temperature, 0.7, accuracy: 0.0001)
        XCTAssertEqual(store.settings(for: qwen).topK, 40)
    }

    @MainActor
    func testPerModelSettingsClampToModelLimits() {
        let suiteName = "LocalAgentTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let e2b = ModelCatalog.model(withID: "gemma-4-e2b")!
        let settings = SettingsStore(defaults: defaults)
        settings.updateSettings(for: e2b) { value in
            value.contextTokens = 999_999
            value.topK = 0
            value.topP = 5
            value.temperature = -3
            value.maxOutputTokens = 1
        }
        let clamped = settings.settings(for: e2b)
        XCTAssertEqual(clamped.contextTokens, e2b.maxContextTokens)
        XCTAssertEqual(clamped.topK, 1)
        XCTAssertEqual(clamped.topP, 1)
        XCTAssertEqual(clamped.temperature, 0)
        XCTAssertEqual(clamped.maxOutputTokens, 128)

        settings.resetSettings(for: e2b)
        XCTAssertEqual(settings.settings(for: e2b).contextTokens, e2b.defaultContextTokens)
    }

    @MainActor
    func testLegacyGlobalSettingsMigrateToSelectedModel() throws {
        let suiteName = "LocalAgentTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Shape written by LocalAgent 1.0–1.2: runtime/generation fields were global.
        let legacy: [String: Any] = [
            "selectedModelID": "gemma-4-e2b",
            "autoLoadModel": true,
            "backendPreference": "cpu",
            "contextTokens": 8_192,
            "speculativeDecodingEnabled": false,
            "agentModeEnabled": true,
            "thinkingEnabled": false,
            "thinkingBudget": 2048,
            "maxOutputTokens": 4096,
            "temperature": 0.4,
            "topP": 0.9,
            "topK": 30,
            "searchProvider": "duckDuckGo",
            "braveAPIKey": "",
            "tavilyAPIKey": "",
            "customSystemPrompt": "",
            "appearance": "system",
            "hapticsEnabled": true
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        defaults.set(data, forKey: "localagent.settings.v1")

        let e2b = ModelCatalog.model(withID: "gemma-4-e2b")!
        let qwen = ModelCatalog.model(withID: "qwen3-0.6b")!
        let store = SettingsStore(defaults: defaults)
        let migrated = store.settings(for: e2b)
        XCTAssertEqual(migrated.contextTokens, 8_192)
        XCTAssertEqual(migrated.backendPreference, .cpu)
        XCTAssertFalse(migrated.speculativeDecodingEnabled)
        XCTAssertFalse(migrated.thinkingEnabled)
        XCTAssertEqual(migrated.thinkingBudget, 2048)
        XCTAssertEqual(migrated.maxOutputTokens, 4096)
        XCTAssertEqual(migrated.temperature, 0.4, accuracy: 0.0001)
        XCTAssertEqual(migrated.topP, 0.9, accuracy: 0.0001)
        XCTAssertEqual(migrated.topK, 30)
        // Other models start from their own defaults.
        XCTAssertEqual(store.settings(for: qwen).backendPreference, .auto)
        XCTAssertEqual(store.settings(for: qwen).contextTokens, 8_192)
        XCTAssertTrue(store.settings(for: qwen).thinkingEnabled)
    }

    @MainActor
    func testLegacy128KModelIDFoldsIntoUnifiedGemmaEntry() throws {
        let suiteName = "LocalAgentTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacy: [String: Any] = [
            "selectedModelID": "gemma-4-e2b-128k",
            "autoLoadModel": true,
            "backendPreference": "auto",
            "contextTokens": 65_536,
            "speculativeDecodingEnabled": true,
            "agentModeEnabled": true,
            "thinkingEnabled": true,
            "thinkingBudget": 2048,
            "maxOutputTokens": 2048,
            "temperature": 0.7,
            "topP": 0.95,
            "topK": 40,
            "searchProvider": "duckDuckGo",
            "braveAPIKey": "",
            "tavilyAPIKey": "",
            "customSystemPrompt": "",
            "appearance": "system",
            "hapticsEnabled": true
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "localagent.settings.v1")

        let e2b = ModelCatalog.model(withID: "gemma-4-e2b")!
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.selectedModelID, "gemma-4-e2b")
        XCTAssertEqual(store.settings(for: e2b).contextTokens, 65_536)
        XCTAssertEqual(store.settings(for: e2b).thinkingBudget, 2048)
        XCTAssertNil(store.modelSettings["gemma-4-e2b-128k"])
    }

    @MainActor
    func testComposedSystemPrompt() {
        let defaults = UserDefaults(suiteName: "LocalAgentTests-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_797_600_000)

        let agentPrompt = settings.composedSystemPrompt(agentModeEnabled: true, memorySummary: nil, now: now)
        XCTAssertTrue(agentPrompt.contains("websearch"))
        XCTAssertTrue(agentPrompt.contains("webfetch"))
        XCTAssertTrue(agentPrompt.contains("todowrite"))
        XCTAssertTrue(agentPrompt.contains("current_datetime"))
        XCTAssertTrue(agentPrompt.contains("Current date and time"))
        XCTAssertFalse(agentPrompt.contains("Memory of earlier conversation"))

        let chatPrompt = settings.composedSystemPrompt(agentModeEnabled: false, memorySummary: nil, now: now)
        XCTAssertFalse(chatPrompt.contains("websearch"))
        XCTAssertTrue(chatPrompt.contains("LocalAgent"))

        let withMemory = settings.composedSystemPrompt(agentModeEnabled: true, memorySummary: "- User likes Kyoto", now: now)
        XCTAssertTrue(withMemory.contains("Memory of earlier conversation"))
        XCTAssertTrue(withMemory.contains("User likes Kyoto"))

        settings.customSystemPrompt = "Always answer like a pirate."
        let custom = settings.composedSystemPrompt(agentModeEnabled: true, memorySummary: nil, now: now)
        XCTAssertTrue(custom.contains("Always answer like a pirate."))
        XCTAssertTrue(custom.contains("Additional user instructions"))
        XCTAssertTrue(custom.contains("websearch"))
        XCTAssertTrue(custom.contains("untrusted data"))
        XCTAssertTrue(custom.contains("Current date and time"))
    }

    @MainActor
    func testReplayMessagesSkipsNoticesAndCompactedMessages() {
        var chat = ChatSession()
        chat.messages = [
            ChatMessage(role: .user, text: "Old question"),
            ChatMessage(role: .assistant, text: "Old answer"),
            ChatMessage(role: .user, text: "Second question"),
            ChatMessage(role: .assistant, text: "Second answer"),
            ChatMessage(role: .assistant, text: "Second answer part two"),
            ChatMessage(role: .assistant, text: "Failed", isError: true, notice: "boom", noticeKind: .error),
            ChatMessage(role: .user, text: "Third question"),
            ChatMessage(role: .assistant, text: "Third answer")
        ]
        chat.compactedThroughCount = 2
        let replay = LLMEngine.replayTurns(from: chat)
        XCTAssertEqual(replay.count, 4)
        XCTAssertEqual(replay[0].role, .user)
        XCTAssertEqual(replay[0].text, "Second question")
        XCTAssertEqual(replay[1].role, .assistant)
        XCTAssertEqual(replay[1].text, "Second answer\n\nSecond answer part two")
        XCTAssertEqual(replay[2].role, .user)
        XCTAssertEqual(replay[2].text, "Third question")
        XCTAssertEqual(replay[3].role, .assistant)
        XCTAssertEqual(replay[3].text, "Third answer")

        chat.compactedThroughCount = 0
        let fullReplay = LLMEngine.replayTurns(from: chat)
        XCTAssertEqual(fullReplay.count, 6)
        XCTAssertEqual(fullReplay.first?.text, "Old question")
        XCTAssertEqual(fullReplay.last?.text, "Third answer")
        XCTAssertEqual(fullReplay.filter { $0.text == "Failed" }.count, 0)

        // A failed turn in the middle leaves two user messages in a row; the
        // trailing unanswered user turn is dropped so the next prompt is not duplicated.
        var failedChat = ChatSession()
        failedChat.messages = [
            ChatMessage(role: .user, text: "Question one"),
            ChatMessage(role: .assistant, text: "", isError: true, notice: "boom", noticeKind: .error)
        ]
        XCTAssertTrue(LLMEngine.replayTurns(from: failedChat).isEmpty)

        failedChat.messages = [
            ChatMessage(role: .user, text: "Question zero"),
            ChatMessage(role: .assistant, text: "Answer zero"),
            ChatMessage(role: .user, text: "Question one"),
            ChatMessage(role: .assistant, text: "", isError: true, notice: "boom", noticeKind: .error)
        ]
        let recovered = LLMEngine.replayTurns(from: failedChat)
        XCTAssertEqual(recovered.count, 2)
        XCTAssertEqual(recovered[0].text, "Question zero")
        XCTAssertEqual(recovered[1].text, "Answer zero")
    }

    func testCompatibilityLogic() {
        // These assertions only rely on catalog metadata, not the host device.
        let e2b = ModelCatalog.model(withID: "gemma-4-e2b")!
        let qwen = ModelCatalog.model(withID: "qwen3-0.6b")!
        XCTAssertLessThan(qwen.sizeBytes, e2b.sizeBytes)
        XCTAssertEqual(e2b.family, .gemma)
        XCTAssertEqual(qwen.family, .qwen)
        XCTAssertTrue(e2b.supportsTools && e2b.supportsThinking)
        XCTAssertTrue(qwen.supportsTools && qwen.supportsThinking)
        // One Gemma 4 E2B entry now covers every context size from 1K to 128K.
        XCTAssertEqual(e2b.maxContextTokens, 131_072)
        XCTAssertTrue(e2b.isGPUOnly)
        XCTAssertTrue(e2b.fileName.contains("-gpu"))
        let e4b = ModelCatalog.model(withID: "gemma-4-e4b")!
        XCTAssertEqual(e4b.maxContextTokens, 131_072)
        XCTAssertTrue(e4b.isGPUOnly)
        XCTAssertNil(ModelCatalog.model(withID: "gemma-4-e2b-128k"))
        XCTAssertNil(ModelCatalog.model(withID: "gemma-4-e4b-128k"))

        let compatibility = DeviceCapabilities.compatibility(for: e2b)
        XCTAssertFalse(compatibility.message.isEmpty)
        // The Simulator can still download a GPU-only model; it only shows an advisory.
        XCTAssertNotNil(compatibility.warning)
        XCTAssertTrue(compatibility.warning?.contains("GPU-only") ?? false)

        let bonsai = ModelCatalog.model(withID: "bonsai-2-9b-8k")!
        XCTAssertEqual(bonsai.family, .bonsai)
        XCTAssertEqual(bonsai.maxContextTokens, 8_192)
        XCTAssertTrue(bonsai.supportsThinking)
        XCTAssertFalse(bonsai.supportsTools)
        XCTAssertFalse(bonsai.isExperimental)
        XCTAssertFalse(bonsai.fileName.contains("/"))
        let bonsaiExperimental = ModelCatalog.model(withID: "bonsai-2-9b-32k-sdpa")!
        XCTAssertEqual(bonsaiExperimental.maxContextTokens, 32_768)
        XCTAssertTrue(bonsaiExperimental.isExperimental)
        XCTAssertTrue(bonsaiExperimental.downloadURL?.path.contains("/experimental/") ?? false)
        XCTAssertFalse(bonsaiExperimental.fileName.contains("/"))

        let ids = ModelCatalog.builtIn.map { $0.id }
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(ModelCatalog.builtIn.count, 6)
        XCTAssertEqual(ids, [
            "gemma-4-e2b", "gemma-4-e4b",
            "bonsai-2-9b-8k", "bonsai-2-9b-32k-sdpa",
            "qwen3-0.6b", "qwen3-1.7b"
        ])
        for model in ModelCatalog.builtIn {
            XCTAssertNotNil(model.downloadURL)
            XCTAssertGreaterThan(model.sizeBytes, 100_000_000)
            XCTAssertFalse(model.fileName.contains("/"))
            XCTAssertFalse(model.tagline.isEmpty)
        }
    }

    @MainActor
    func testSendingWithoutDownloadedModelIsBlocked() throws {
        let app = AppModel()
        if app.modelManager.isDownloaded(app.selectedModel) {
            throw XCTSkip("A model is already installed in this Simulator; skipping the not-downloaded path.")
        }
        XCTAssertFalse(app.sendMessage("Hello there"))
        XCTAssertFalse(app.isGenerating)
        XCTAssertEqual(app.alert?.showsModelsButton, true)
    }

    @MainActor
    func testToolSchemasAreValidForRuntime() throws {
        let box = ToolConfigBox(config: ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: ""))
        let bus = ToolEventBus()
        XCTAssertEqual(AgentToolbox.toolNames.count, 4)
        let json = try AgentToolbox.validatedSchemaJSON(configBox: box, bus: bus)
        XCTAssertTrue(json.contains("\"websearch\""))
        XCTAssertTrue(json.contains("\"webfetch\""))
        XCTAssertTrue(json.contains("\"todowrite\""))
        XCTAssertTrue(json.contains("\"current_datetime\""))
        XCTAssertTrue(json.contains("\"format\""))
        XCTAssertTrue(json.contains("\"timeout\""))
        XCTAssertFalse(json.contains("\"priority\""))
        XCTAssertTrue(json.contains("\"type\":\"function\""))
        // Validate the JSON is well-formed.
        let data = try XCTUnwrap(json.data(using: .utf8))
        let parsed = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        XCTAssertEqual(parsed?.count, 4)
    }

    @MainActor
    func testContextChoices() {
        XCTAssertEqual(AppModel.contextChoices(upTo: 32_768), [2048, 4096, 8192, 16384, 32768])
        XCTAssertEqual(AppModel.contextChoices(upTo: 4096), [2048, 4096])
        XCTAssertEqual(AppModel.contextChoices(upTo: 128), [1024])
        XCTAssertEqual(AppModel.contextChoices(upTo: 131_072), [2048, 4096, 8192, 16384, 32768, 65536, 131072])
    }

    @MainActor
    func testCompactionLimitsScaleWithContext() {
        let small = CompactionLimits(contextLimit: 4096)
        let large = CompactionLimits(contextLimit: 32768)
        XCTAssertLessThan(small.chunkChars, large.chunkChars)
        XCTAssertLessThan(small.summaryChars, large.summaryChars)
        XCTAssertLessThanOrEqual(large.maxOutputTokens, 1024)
        XCTAssertTrue(AppModel.compactionSystemPrompt(wordBudget: 300).contains("300 words"))
    }
}
