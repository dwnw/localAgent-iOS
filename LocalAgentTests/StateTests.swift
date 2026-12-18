import XCTest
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
    func testSettingsPersistence() {
        let suiteName = "LocalAgentTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.selectedModelID, "gemma-4-e2b")
        XCTAssertEqual(settings.contextTokens, 16_384)
        settings.selectedModelID = "qwen3-0.6b"
        settings.contextTokens = 8_192
        settings.temperature = 0.35
        settings.agentModeEnabled = false
        settings.braveAPIKey = "test-key"
        settings.searchProvider = .brave

        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.selectedModelID, "qwen3-0.6b")
        XCTAssertEqual(restored.contextTokens, 8_192)
        XCTAssertEqual(restored.temperature, 0.35, accuracy: 0.0001)
        XCTAssertFalse(restored.agentModeEnabled)
        XCTAssertEqual(restored.braveAPIKey, "test-key")
        XCTAssertEqual(restored.searchProvider, .brave)

        restored.resetToDefaults()
        XCTAssertEqual(restored.selectedModelID, "gemma-4-e2b")
        XCTAssertTrue(restored.agentModeEnabled)
        XCTAssertEqual(restored.searchProvider, .duckDuckGo)
    }

    @MainActor
    func testComposedSystemPrompt() {
        let defaults = UserDefaults(suiteName: "LocalAgentTests-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_797_600_000)

        let agentPrompt = settings.composedSystemPrompt(agentModeEnabled: true, memorySummary: nil, now: now)
        XCTAssertTrue(agentPrompt.contains("web_search"))
        XCTAssertTrue(agentPrompt.contains("fetch_url"))
        XCTAssertTrue(agentPrompt.contains("Current date and time"))
        XCTAssertFalse(agentPrompt.contains("Memory of earlier conversation"))

        let chatPrompt = settings.composedSystemPrompt(agentModeEnabled: false, memorySummary: nil, now: now)
        XCTAssertFalse(chatPrompt.contains("web_search"))
        XCTAssertTrue(chatPrompt.contains("LocalAgent"))

        let withMemory = settings.composedSystemPrompt(agentModeEnabled: true, memorySummary: "- User likes Kyoto", now: now)
        XCTAssertTrue(withMemory.contains("Memory of earlier conversation"))
        XCTAssertTrue(withMemory.contains("User likes Kyoto"))

        settings.customSystemPrompt = "Always answer like a pirate."
        let custom = settings.composedSystemPrompt(agentModeEnabled: true, memorySummary: nil, now: now)
        XCTAssertTrue(custom.hasPrefix("Always answer like a pirate."))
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
        XCTAssertGreaterThanOrEqual(e2b.maxContextTokens, 32_768)
        let message = DeviceCapabilities.compatibility(for: e2b).message
        XCTAssertFalse(message.isEmpty)

        let longContext = ModelCatalog.model(withID: "gemma-4-e2b-128k")!
        XCTAssertEqual(longContext.maxContextTokens, 131_072)
        XCTAssertTrue(longContext.isGPUOnly)
        XCTAssertEqual(ModelCatalog.model(withID: "gemma-4-e4b-128k")?.maxContextTokens, 131_072)
        let ids = ModelCatalog.builtIn.map { $0.id }
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(ModelCatalog.builtIn.count, 6)
        for model in ModelCatalog.builtIn {
            XCTAssertNotNil(model.downloadURL)
            XCTAssertGreaterThan(model.sizeBytes, 100_000_000)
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
        XCTAssertEqual(AgentToolbox.toolNames.count, 3)
        let json = try AgentToolbox.validatedSchemaJSON(configBox: box, bus: bus)
        XCTAssertTrue(json.contains("\"web_search\""))
        XCTAssertTrue(json.contains("\"fetch_url\""))
        XCTAssertTrue(json.contains("\"current_datetime\""))
        XCTAssertTrue(json.contains("\"type\":\"function\""))
        // Validate the JSON is well-formed.
        let data = try XCTUnwrap(json.data(using: .utf8))
        let parsed = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        XCTAssertEqual(parsed?.count, 3)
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
