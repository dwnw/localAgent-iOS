import Foundation
import Observation
import LiteRTLM

// MARK: - Public event & state types

enum LLMEngineState: Equatable {
    case idle
    case loading(String)
    case ready(String)
    case failed(String)
}

struct LLMRuntimeCapabilities: Equatable, Sendable {
    let maxContextTokens: Int
    let isDynamicContext: Bool
    let supportsThinking: Bool
    let supportsFunctionCalling: Bool
    let supportsSpeculativeDecoding: Bool
    let supportsGPU: Bool
    let supportsCPU: Bool
}

struct LLMFinishInfo: Sendable {
    let finishReason: String?
    let totalDuration: Double
    let timeToFirstToken: Double?
    let contextTokens: Int
    let completionTokens: Int?
    let tokensPerSecond: Double?
}

enum LLMStreamEvent: Sendable {
    case tool(ToolActivity)
    case thinking(String)
    case text(String)
    case finished(LLMFinishInfo)
}

enum LLMEngineError: LocalizedError {
    case notReady
    case notAnLLM
    case incompleteTurn

    var errorDescription: String? {
        switch self {
        case .notReady:
            return "The model is not loaded yet."
        case .notAnLLM:
            return "This file is not a LiteRT-LM language model bundle."
        case .incompleteTurn:
            return "The model stopped unexpectedly before finishing its response."
        }
    }
}

// MARK: - Engine controller

/// Owns the LiteRT-LM `Engine` and the active `Conversation`. All UI-facing
/// properties are main-actor isolated; native inference itself runs on the
/// runtime's own threads.
@MainActor
@Observable
final class LLMEngine {
    var loadState: LLMEngineState = .idle
    var contextLimit: Int = 0
    var capabilities: LLMRuntimeCapabilities?
    var backendIsGPU: Bool = false
    /// A human-readable note when the runtime fell back to a safer configuration.
    var fallbackNote: String?

    @ObservationIgnored private var engine: Engine?
    @ObservationIgnored private var loadedModel: LocalModel?
    @ObservationIgnored private var conversation: Conversation?
    @ObservationIgnored private var conversationChatID: UUID?
    @ObservationIgnored private var conversationSignature: String?
    @ObservationIgnored private var appliedConfigurationKey: String?
    @ObservationIgnored private var loadingKey: String?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadToken: Int = 0
    @ObservationIgnored private var conversationCloseTask: Task<Void, Never>?
    @ObservationIgnored private let toolBus = ToolEventBus()
    @ObservationIgnored private let configBox = ToolConfigBox(
        config: ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
    )

    var readyModelID: String? {
        if case .ready(let id) = loadState { return id }
        return nil
    }

    var isReady: Bool { readyModelID != nil }

    var isLoading: Bool {
        if case .loading = loadState { return true }
        return false
    }

    var errorMessage: String? {
        if case .failed(let message) = loadState { return message }
        return nil
    }

    // MARK: Loading

    private struct LoadOptions: Sendable {
        let model: LocalModel
        let modelID: String
        let modelName: String
        let filePath: String
        let requestedContextTokens: Int
        let fallbackMaxContext: Int
        let backendPreference: BackendPreference
        let speculativeEnabled: Bool
        let isSimulator: Bool
        let engineCachePath: String
    }

    private struct InspectedModel: Sendable {
        let isLLM: Bool
        let maxContextTokens: Int
        let isDynamicContext: Bool
        let supportsThinking: Bool
        let supportsFunctionCalling: Bool
        let supportsSpeculativeDecoding: Bool
        let supportsGPU: Bool
        let supportsCPU: Bool
    }

    /// Loads a model into memory. Repeated calls with the same configuration are
    /// coalesced, and a newer call supersedes an older in-flight load.
    func load(model: LocalModel, fileURL: URL, settings: SettingsStore) async {
        let modelSettings = settings.settings(for: model)
        let key = Self.configurationKey(model: model, fileURL: fileURL, modelSettings: modelSettings)
        if case .ready(let id) = loadState, id == model.id, appliedConfigurationKey == key {
            return
        }
        if let active = loadTask, loadingKey == key {
            await active.value
            return
        }

        loadToken += 1
        let token = loadToken
        loadTask?.cancel()
        loadingKey = key

        let options = LoadOptions(
            model: model,
            modelID: model.id,
            modelName: model.name,
            filePath: fileURL.path,
            requestedContextTokens: modelSettings.contextTokens,
            fallbackMaxContext: model.maxContextTokens,
            backendPreference: modelSettings.backendPreference,
            speculativeEnabled: modelSettings.speculativeDecodingEnabled,
            isSimulator: DeviceCapabilities.isSimulator,
            engineCachePath: ModelStorage.engineCacheDirectory.path
        )

        loadState = .loading(model.id)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoad(options: options, key: key, token: token)
        }
        loadTask = task
        await task.value
    }

    private static func configurationKey(model: LocalModel, fileURL: URL, modelSettings: PerModelSettings) -> String {
        let backend = DeviceCapabilities.isSimulator ? "sim-cpu" : modelSettings.backendPreference.rawValue
        return "\(model.id)|\(fileURL.path)|\(modelSettings.contextTokens)|\(backend)|\(modelSettings.speculativeDecodingEnabled)"
    }

    private func performLoad(options: LoadOptions, key: String, token: Int) async {
        await resetConversation()
        engine = nil
        loadedModel = nil
        contextLimit = 0
        capabilities = nil
        backendIsGPU = false
        fallbackNote = nil
        appliedConfigurationKey = nil

        guard token == loadToken else { return }

        let fileURL = URL(fileURLWithPath: options.filePath)
        let inspected: InspectedModel
        do {
            inspected = try await Self.inspectModel(at: fileURL)
        } catch {
            guard token == loadToken else { return }
            loadState = .failed(Self.describeLoadFailure(error, modelName: options.modelName))
            loadingKey = nil
            loadTask = nil
            return
        }

        guard token == loadToken else { return }
        guard inspected.isLLM else {
            loadState = .failed("\(options.modelName) is not a LiteRT-LM language model bundle.")
            loadingKey = nil
            loadTask = nil
            return
        }

        // `maxContextTokens()` reports the bundle's default context, which can
        // be much lower than what a dynamic runtime actually accepts (for
        // example Gemma 4 works up to 128K even when metadata defaults lower).
        // For dynamic bundles the catalog maximum is the real upper bound; for
        // static graphs the reported size is fixed.
        let metadataContext = inspected.maxContextTokens > 0 ? inspected.maxContextTokens : options.fallbackMaxContext
        let effectiveMaxContext: Int
        let appliedContext: Int
        if inspected.isDynamicContext {
            effectiveMaxContext = max(metadataContext, options.fallbackMaxContext)
            appliedContext = min(max(options.requestedContextTokens, 1024), max(1024, effectiveMaxContext))
        } else {
            effectiveMaxContext = max(1024, metadataContext)
            appliedContext = effectiveMaxContext
        }

        if inspected.supportsGPU && !inspected.supportsCPU && (options.isSimulator || options.backendPreference == .cpu) {
            loadState = .failed("\(options.modelName) is a GPU-only bundle. Set Compute backend to Auto or GPU and run it on a physical iPhone or iPad — the Simulator and CPU mode cannot load it.")
            loadingKey = nil
            loadTask = nil
            return
        }

        let wantsGPU = !options.isSimulator && options.backendPreference != .cpu && inspected.supportsGPU
        let specAllowed = options.speculativeEnabled && inspected.supportsSpeculativeDecoding
        struct Attempt {
            let backend: Backend
            let isGPU: Bool
            let usesSpeculative: Bool
            let label: String
        }
        var attempts: [Attempt] = []
        if wantsGPU {
            attempts.append(Attempt(backend: .gpu, isGPU: true, usesSpeculative: specAllowed, label: "GPU"))
            if specAllowed {
                attempts.append(Attempt(backend: .gpu, isGPU: true, usesSpeculative: false, label: "GPU without MTP"))
            }
            if inspected.supportsCPU {
                attempts.append(Attempt(backend: .cpu(), isGPU: false, usesSpeculative: false, label: "CPU"))
            }
        } else {
            attempts.append(Attempt(backend: .cpu(), isGPU: false, usesSpeculative: specAllowed, label: "CPU"))
            if specAllowed {
                attempts.append(Attempt(backend: .cpu(), isGPU: false, usesSpeculative: false, label: "CPU without MTP"))
            }
        }

        var lastError: Error?
        for attempt in attempts {
            guard token == loadToken else { return }
            do {
                let speculative: SpeculativeDecodingConfig? = attempt.usesSpeculative
                    ? SpeculativeDecodingConfig(mode: .adaptive)
                    : nil
                let config = try EngineConfig(
                    modelPath: fileURL.path,
                    backend: attempt.backend,
                    maxNumTokens: appliedContext,
                    cacheDir: options.engineCachePath,
                    speculativeDecodingConfig: speculative
                )
                let candidate = Engine(engineConfig: config)
                try await candidate.initialize()

                guard token == loadToken else { return }
                engine = candidate
                loadedModel = options.model
                contextLimit = appliedContext
                capabilities = LLMRuntimeCapabilities(
                    maxContextTokens: effectiveMaxContext,
                    isDynamicContext: inspected.isDynamicContext,
                    supportsThinking: inspected.supportsThinking,
                    supportsFunctionCalling: inspected.supportsFunctionCalling,
                    supportsSpeculativeDecoding: inspected.supportsSpeculativeDecoding,
                    supportsGPU: inspected.supportsGPU,
                    supportsCPU: inspected.supportsCPU
                )
                backendIsGPU = attempt.isGPU
                appliedConfigurationKey = key
                loadingKey = nil
                loadState = .ready(options.modelID)

                var notes: [String] = []
                if options.isSimulator {
                    notes.append("The Simulator runs CPU-only.")
                } else if wantsGPU && !attempt.isGPU {
                    notes.append("GPU was unavailable, so LocalAgent fell back to CPU.")
                }
                if specAllowed && !attempt.usesSpeculative && attempt.label != "CPU" {
                    notes.append("MTP speculative decoding was unavailable for this bundle.")
                }
                fallbackNote = notes.isEmpty ? nil : notes.joined(separator: " ")
                loadTask = nil
                return
            } catch {
                lastError = error
                continue
            }
        }

        guard token == loadToken else { return }
        loadState = .failed(Self.describeLoadFailure(lastError, modelName: options.modelName))
        loadingKey = nil
        loadTask = nil
    }

    /// Releases the model and any active conversation.
    func unload() async {
        loadToken += 1
        loadTask?.cancel()
        loadTask = nil
        loadingKey = nil
        appliedConfigurationKey = nil
        await resetConversation()
        engine = nil
        loadedModel = nil
        contextLimit = 0
        capabilities = nil
        backendIsGPU = false
        fallbackNote = nil
        loadState = .idle
    }

    private static func inspectModel(at fileURL: URL) async throws -> InspectedModel {
        try await Task.detached(priority: .userInitiated) {
            let info = try ModelInfo(throwingModelPath: fileURL.path)
            let llm = info.llm
            let backends = info.supportedBackends(for: .text)
            let supportsGPU = backends.isEmpty ? true : backends.contains(.gpu)
            let supportsCPU = backends.isEmpty ? true : backends.contains(.cpu)
            return InspectedModel(
                isLLM: info.isLlmModel(),
                maxContextTokens: info.maxContextTokens(),
                isDynamicContext: info.isDynamicContext(),
                supportsThinking: llm?.supportsThinking() ?? false,
                supportsFunctionCalling: llm?.supportsFunctionCalling() ?? false,
                supportsSpeculativeDecoding: llm?.hasSpeculativeDecodingSupport() ?? false,
                supportsGPU: supportsGPU,
                supportsCPU: supportsCPU
            )
        }.value
    }

    private static func describeLoadFailure(_ error: Error?, modelName: String) -> String {
        let raw = error?.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown error"
        let lower = raw.lowercased()
        if lower.contains("memory") || lower.contains("alloc") || lower.contains("resource") {
            return "\(modelName) ran out of memory while loading. Close other apps, choose a smaller model, or lower the context window in that model’s settings."
        }
        if lower.contains("no such file") || lower.contains("not found") || lower.contains("does not exist") {
            return "\(modelName)'s model file is missing. Download it again from the Models tab."
        }
        return "Couldn't load \(modelName). \(raw.truncated(to: 280))"
    }

    // MARK: Conversation lifecycle

    /// Closes the active conversation. Safe to call while a turn is streaming:
    /// `Conversation.close()` cancels native work and waits for it to unwind.
    func resetConversation() async {
        toolBus.setHandler(nil)
        let existing = conversation
        conversation = nil
        conversationChatID = nil
        conversationSignature = nil
        let previous = conversationCloseTask
        guard existing != nil || previous != nil else { return }
        // Chain closes so a new conversation is never created while the
        // previous native conversation is still unwinding.
        let closeTask = Task { @MainActor in
            if let previous {
                await previous.value
            }
            if let existing {
                await Task.detached(priority: .userInitiated) {
                    existing.close()
                }.value
            }
        }
        conversationCloseTask = closeTask
        await closeTask.value
    }

    /// Cancels current generation or compaction work. If a model is still
    /// loading, the load is abandoned. The next turn rebuilds the conversation
    /// from the persisted transcript.
    func cancelCurrent() async {
        if isLoading {
            await unload()
        } else {
            await resetConversation()
        }
    }

    private func makeConversation(chat: ChatSession, settings: SettingsStore) async throws -> Conversation {
        let runtimeConfig = settings.settings(for: loadedModel ?? ModelCatalog.builtIn[0])
        configBox.update(ToolRuntimeConfig(
            provider: settings.searchProvider,
            braveAPIKey: settings.braveAPIKey,
            tavilyAPIKey: settings.tavilyAPIKey,
            compactModel: loadedModel?.id == "gemma-4-e2b",
            contextLimit: contextLimit > 0 ? contextLimit : runtimeConfig.contextTokens,
            maxOutputTokens: runtimeConfig.maxOutputTokens,
            thinkingBudget: runtimeConfig.thinkingBudget,
            thinkingEnabled: runtimeConfig.thinkingEnabled
        ))
        let agentMode = settings.agentModeEnabled
        let runtime = runtimeSettings(settings)
        let signature = "\(agentMode)|\(runtime.topK)|\(runtime.topP)|\(runtime.temperature)|\(runtime.thinkingEnabled)|\(runtime.thinkingBudget)|\(settings.customSystemPrompt.hashValue)"
        if let existing = conversation,
           conversationChatID == chat.id,
           existing.isAlive,
           conversationSignature == signature {
            return existing
        }
        await resetConversation()
        guard let engine else { throw LLMEngineError.notReady }
        let config = try buildConversationConfig(chat: chat, settings: settings, runtime: runtime)
        let created = try await engine.createConversation(with: config)
        conversation = created
        conversationChatID = chat.id
        conversationSignature = signature
        return created
    }

    private func runtimeSettings(_ settings: SettingsStore) -> PerModelSettings {
        settings.settings(for: loadedModel ?? ModelCatalog.builtIn[0])
    }

    private func buildConversationConfig(chat: ChatSession, settings: SettingsStore, runtime: PerModelSettings) throws -> ConversationConfig {
        let systemText = settings.composedSystemPrompt(
            agentModeEnabled: settings.agentModeEnabled,
            memorySummary: chat.memorySummary,
            compactModel: loadedModel?.id == "gemma-4-e2b"
        )
        let sampler = try SamplerConfig(
            topK: max(1, runtime.topK),
            topP: Float(min(max(runtime.topP, 0.0), 1.0)),
            temperature: Float(max(0.0, runtime.temperature))
        )
        let tools: [any ToolProtocol] = settings.agentModeEnabled
            ? AgentToolbox.makeTools(configBox: configBox, bus: toolBus)
            : []
        let supportsThinking = capabilities?.supportsThinking ?? false
        let thinking: ThinkingConfig? = supportsThinking
            ? ThinkingConfig(
                enableThinking: runtime.thinkingEnabled,
                thinkingTokenBudget: runtime.thinkingEnabled ? runtime.thinkingBudget : 0
            )
            : nil
        return ConversationConfig(
            systemMessage: Message(systemText, role: .system),
            initialMessages: Self.replayMessages(from: chat),
            tools: tools,
            samplerConfig: sampler,
            enableToolCallStreaming: false,
            thinkingConfig: thinking,
            automaticToolCalling: true,
            enableResponseFormat: false
        )
    }

    /// A single persisted turn prepared for replay into a fresh conversation.
    struct ReplayTurn: Equatable, Sendable {
        let role: ChatRole
        let text: String
    }

    /// Converts persisted user/assistant turns into replayable turns. Notices,
    /// failed placeholders, messages covered by a memory summary and empty
    /// messages are skipped; consecutive same-role turns are merged; leading
    /// assistant and trailing user turns are dropped so the chat template
    /// always sees a clean alternating history.
    static func replayTurns(from chat: ChatSession) -> [ReplayTurn] {
        let start = min(max(0, chat.compactedThroughCount), chat.messages.count)
        var turns: [ReplayTurn] = []
        for message in chat.messages.dropFirst(start) {
            guard message.role == .user || message.role == .assistant else { continue }
            guard !message.isStreaming, !message.isError, message.noticeKind != .error, message.noticeKind != .compaction else { continue }
            let cleaned = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            if let last = turns.last, last.role == message.role {
                turns[turns.count - 1] = ReplayTurn(role: last.role, text: last.text + "\n\n" + cleaned)
            } else {
                turns.append(ReplayTurn(role: message.role, text: cleaned))
            }
        }
        while turns.first?.role == .assistant {
            turns.removeFirst()
        }
        while turns.last?.role == .user {
            turns.removeLast()
        }
        return turns
    }

    /// Converts the replayable turns into LiteRT-LM initial messages.
    static func replayMessages(from chat: ChatSession) -> [Message] {
        replayTurns(from: chat).map { turn in
            Message(turn.text, role: turn.role == .user ? .user : .model)
        }
    }

    private func messageThinkingConfig(settings: SettingsStore) -> ThinkingConfig? {
        guard capabilities?.supportsThinking ?? false else { return nil }
        let runtime = runtimeSettings(settings)
        return ThinkingConfig(
            enableThinking: runtime.thinkingEnabled,
            thinkingTokenBudget: runtime.thinkingEnabled ? runtime.thinkingBudget : 0
        )
    }

    private func effectiveMaxOutputTokens(settings: SettingsStore) -> Int {
        let runtime = runtimeSettings(settings)
        let limit = contextLimit > 0 ? contextLimit : max(2048, runtime.contextTokens)
        let room = max(256, limit - 1024)
        return min(max(128, runtime.maxOutputTokens), room)
    }

    // MARK: Streaming a turn

    /// Streams a complete agent turn for `prompt`. Native automatic tool calling
    /// executes our web tools and reports them as `.tool` events; the model then
    /// continues until it produces its final answer.
    func streamTurn(
        chat: ChatSession,
        prompt: String,
        settings: SettingsStore,
        research: ResearchResult? = nil
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                do {
                    let activeConversation = try await self.makeConversation(chat: chat, settings: settings)
                    let startTokens = (try? activeConversation.getTokenCount()) ?? 0
                    self.toolBus.setHandler { activity in
                        continuation.yield(.tool(activity))
                    }
                    defer { self.toolBus.setHandler(nil) }

                    let startedAt = Date()
                    var firstTokenAt: Date?
                    var finishReason: String?

                    let modelPrompt = AgentHarness.modelPrompt(prompt: prompt, research: research)
                    let stream = activeConversation.sendMessageStream(
                        Message(modelPrompt),
                        maxOutputTokens: self.effectiveMaxOutputTokens(settings: settings),
                        thinkingConfig: self.messageThinkingConfig(settings: settings)
                    )

                    // Coalesce fast token streams into ~20 UI updates per second so
                    // markdown parsing and SwiftUI layout stay smooth.
                    var pendingText = ""
                    var pendingThinking = ""
                    var lastFlush = Date()

                    for try await chunk in stream {
                        if Task.isCancelled { break }
                        if let reason = chunk.finishReason {
                            finishReason = reason
                            continue
                        }
                        for (channel, value) in chunk.channels where channel != "tool_call" && !value.isEmpty {
                            pendingThinking += value
                        }
                        for content in chunk.contents {
                            if case .text(let text) = content, !text.isEmpty {
                                pendingText += text
                            }
                        }
                        if !pendingText.isEmpty || !pendingThinking.isEmpty {
                            let now = Date()
                            if now.timeIntervalSince(lastFlush) >= 0.05 || pendingText.count + pendingThinking.count >= 72 {
                                if !pendingThinking.isEmpty {
                                    if firstTokenAt == nil { firstTokenAt = now }
                                    continuation.yield(.thinking(pendingThinking))
                                    pendingThinking = ""
                                }
                                if !pendingText.isEmpty {
                                    if firstTokenAt == nil { firstTokenAt = now }
                                    continuation.yield(.text(pendingText))
                                    pendingText = ""
                                }
                                lastFlush = now
                            }
                        }
                    }

                    if !Task.isCancelled {
                        if !pendingThinking.isEmpty {
                            if firstTokenAt == nil { firstTokenAt = Date() }
                            continuation.yield(.thinking(pendingThinking))
                        }
                        if !pendingText.isEmpty {
                            if firstTokenAt == nil { firstTokenAt = Date() }
                            continuation.yield(.text(pendingText))
                        }
                    }

                    if Task.isCancelled {
                        continuation.finish(throwing: CancellationError())
                        return
                    }
                    guard finishReason != nil, activeConversation.isAlive else {
                        continuation.finish(throwing: CancellationError())
                        return
                    }

                    let endTokens = (try? activeConversation.getTokenCount()) ?? startTokens
                    let finishedAt = Date()
                    let totalDuration = finishedAt.timeIntervalSince(startedAt)
                    let timeToFirstToken = firstTokenAt.map { $0.timeIntervalSince(startedAt) }
                    let delta = max(0, endTokens - startTokens)
                    let decodeSeconds = max(0.001, totalDuration - (timeToFirstToken ?? 0))
                    let tokensPerSecond = delta > 0 ? Double(delta) / decodeSeconds : nil

                    continuation.yield(.finished(LLMFinishInfo(
                        finishReason: finishReason,
                        totalDuration: totalDuration,
                        timeToFirstToken: timeToFirstToken,
                        contextTokens: endTokens,
                        completionTokens: delta > 0 ? delta : nil,
                        tokensPerSecond: tokensPerSecond
                    )))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    // MARK: Query rewriting for research follow-ups

    /// Uses the loaded model to rewrite a follow-up into a standalone search
    /// query using conversation history and the persisted research state.
    /// Returns `nil` on any failure so callers can fall back deterministically.
    func rewriteResearchQuery(
        prompt: String,
        history: [ChatMessage],
        state: ResearchResult?
    ) async -> String? {
        guard let engine, isReady else { return nil }
        let recent = history.suffix(6).compactMap { message -> String? in
            guard message.role == .user || message.role == .assistant else { return nil }
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let label = message.role == .user ? "User" : "Assistant"
            return "\(label): \(text.truncated(to: 420))"
        }.joined(separator: "\n")

        var stateLines: [String] = []
        if let state {
            stateLines.append("Previous research query: \(state.query)")
            if !state.entities.isEmpty {
                stateLines.append("Resolved entities: \(state.entities.joined(separator: ", "))")
            }
            if !state.aspects.isEmpty {
                stateLines.append("Aspects already requested: \(state.aspects.joined(separator: ", "))")
            }
            if !state.sources.isEmpty {
                let sourceTitles = state.sources.prefix(3).map { $0.title }.joined(separator: "; ")
                stateLines.append("Previous sources: \(sourceTitles)")
            }
        }
        let stateText = stateLines.isEmpty ? "(none)" : stateLines.joined(separator: "\n")
        let system = """
        You rewrite the user's latest message into one standalone web search query. Resolve references like "both devices", "it", "them", and "the specs" using the conversation history and previous research state. Keep product names, model numbers, and requested aspects. Output only the search query, with no explanation, quotes, or markdown.
        """
        let userPrompt = """
        Conversation history:
        \(recent.isEmpty ? "(none)" : recent)

        Previous research state:
        \(stateText)

        Latest user message: \(prompt)

        Standalone search query:
        """
        do {
            let sampler = try SamplerConfig(topK: 20, topP: 0.9, temperature: 0.1)
            let noThinking = ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0)
            let config = ConversationConfig(
                systemMessage: Message(system, role: .system),
                initialMessages: [],
                tools: [],
                samplerConfig: sampler,
                enableToolCallStreaming: false,
                thinkingConfig: noThinking,
                automaticToolCalling: false,
                enableResponseFormat: false
            )
            let temporary = try await engine.createConversation(with: config)
            let responseText: String
            do {
                let response = try await temporary.sendMessage(
                    Message(userPrompt),
                    maxOutputTokens: 64,
                    thinkingConfig: noThinking
                )
                responseText = response.toString
            } catch {
                await Task.detached(priority: .userInitiated) {
                    temporary.close()
                }.value
                return nil
            }
            await Task.detached(priority: .userInitiated) {
                temporary.close()
            }.value
            return Self.cleanedRewrittenQuery(responseText)
        } catch {
            return nil
        }
    }

    /// Model-in-the-loop research planning. Sees a compact observation bundle
    /// and proposes the next searches / URL fetches, or says it is done.
    func planResearchStep(observation: ResearchObservation) async -> ResearchPlanStep? {
        guard let engine, isReady else { return nil }
        let system = """
        You are the planning module of a web research agent. Given the user's question, today's date, current evidence, missing fields and recent search results, decide the next best research action. Return ONLY a JSON object with keys: "thought" (brief reasoning), "search_queries" (array of 0-2 targeted search queries), "fetch_urls" (array of 0-2 public http(s) URLs worth reading directly, such as official specs pages or promising results), and "done" (boolean, true only when evidence is sufficient). Resolve vague device names to concrete current model names. Prefer official specifications pages and reputable review/comparison sources. Do not repeat previous searches. If specs are requested, look for exact numbers (mAh, display size, chipset, RAM, storage, megapixels, weight, price).
        """
        let searchesText = observation.searches.isEmpty
            ? "(none)"
            : observation.searches.map { "- \($0)" }.joined(separator: "\n")
        let sourcesText = observation.sourceSummaries.isEmpty
            ? "(none)"
            : observation.sourceSummaries.joined(separator: "\n")
        let resultsText = observation.resultSummaries.isEmpty
            ? "(none)"
            : observation.resultSummaries.map { "- \($0)" }.joined(separator: "\n")
        let userPrompt = """
        Today: \(observation.today)
        User question: \(observation.question)
        Round: \(observation.round)
        Known entities: \(observation.entities.isEmpty ? "(none)" : observation.entities.joined(separator: ", "))
        Requested aspects: \(observation.requestedAspects.isEmpty ? "(none)" : observation.requestedAspects.joined(separator: ", "))
        Missing aspects: \(observation.missingAspects.isEmpty ? "none" : observation.missingAspects.joined(separator: ", "))
        Missing entities: \(observation.missingEntities.isEmpty ? "none" : observation.missingEntities.joined(separator: ", "))

        Previous searches:
        \(searchesText)

        Evidence sources already read:
        \(sourcesText)

        Recent search results (title — URL — snippet):
        \(resultsText)

        Next action JSON:
        """
        do {
            let sampler = try SamplerConfig(topK: 20, topP: 0.9, temperature: 0.15)
            let noThinking = ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0)
            let config = ConversationConfig(
                systemMessage: Message(system, role: .system),
                initialMessages: [],
                tools: [],
                samplerConfig: sampler,
                enableToolCallStreaming: false,
                thinkingConfig: noThinking,
                automaticToolCalling: false,
                enableResponseFormat: false
            )
            let temporary = try await engine.createConversation(with: config)
            let responseText: String
            do {
                let response = try await temporary.sendMessage(
                    Message(userPrompt),
                    maxOutputTokens: 260,
                    thinkingConfig: noThinking
                )
                responseText = response.toString
            } catch {
                await Task.detached(priority: .userInitiated) {
                    temporary.close()
                }.value
                return nil
            }
            await Task.detached(priority: .userInitiated) {
                temporary.close()
            }.value
            return Self.parseResearchPlan(responseText)
        } catch {
            return nil
        }
    }

    nonisolated static func parseResearchPlan(_ raw: String) -> ResearchPlanStep? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start < end else { return nil }
        let json = String(trimmed[start...end])
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let thought = (object["thought"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var queries: [String] = []
        if let list = object["search_queries"] as? [String] {
            queries = list
        } else if let list = object["queries"] as? [String] {
            queries = list
        } else if let single = object["search_query"] as? String {
            queries = [single]
        }
        var urls: [String] = []
        if let list = object["fetch_urls"] as? [String] {
            urls = list
        } else if let list = object["urls"] as? [String] {
            urls = list
        } else if let single = object["fetch_url"] as? String {
            urls = [single]
        }
        queries = queries
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        urls = urls
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let done = (object["done"] as? Bool) ?? (queries.isEmpty && urls.isEmpty)
        guard !thought.isEmpty || !queries.isEmpty || !urls.isEmpty || object["done"] != nil else {
            return nil
        }
        return ResearchPlanStep(thought: thought, searchQueries: queries, fetchURLs: urls, done: done)
    }

    /// Model-based answer verification. Judges whether the draft satisfies every
    /// part of the user's question and is grounded in the evidence, without
    /// relying on keyword checklists.
    func critiqueAnswer(
        question: String,
        draft: String,
        research: ResearchResult
    ) async -> AgentHarness.AnswerCritique? {
        guard let engine, isReady else { return nil }
        let evidence = AgentHarness.evidenceText(for: research)
        let system = """
        You are the verification module of a research agent. Check whether the draft answer fully and faithfully answers the user's actual question using ONLY facts present in the supplied evidence, with correct source citations like [1]. Judge the question on its own terms: if the user asked for specific details such as numbers, dates, prices, specs, names, comparisons, or reviews, verify those details are actually present and supported; do not apply a fixed checklist to unrelated questions. Also check that underlying claims and numbers are supported by the evidence. Return ONLY JSON with keys "satisfied" (boolean) and "issues" (array of concise strings, empty when satisfied).
        """
        let userPrompt = """
        User question:
        \(question)

        Draft answer:
        \(draft)

        <research_evidence>
        \(evidence)
        </research_evidence>

        Verification JSON:
        """
        do {
            let sampler = try SamplerConfig(topK: 20, topP: 0.9, temperature: 0.1)
            let noThinking = ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0)
            let config = ConversationConfig(
                systemMessage: Message(system, role: .system),
                initialMessages: [],
                tools: [],
                samplerConfig: sampler,
                enableToolCallStreaming: false,
                thinkingConfig: noThinking,
                automaticToolCalling: false,
                enableResponseFormat: false
            )
            let temporary = try await engine.createConversation(with: config)
            let responseText: String
            do {
                let response = try await temporary.sendMessage(
                    Message(userPrompt),
                    maxOutputTokens: 220,
                    thinkingConfig: noThinking
                )
                responseText = response.toString
            } catch {
                await Task.detached(priority: .userInitiated) {
                    temporary.close()
                }.value
                return nil
            }
            await Task.detached(priority: .userInitiated) {
                temporary.close()
            }.value
            return Self.parseAnswerCritique(responseText)
        } catch {
            return nil
        }
    }

    nonisolated static func parseAnswerCritique(_ raw: String) -> AgentHarness.AnswerCritique? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start < end else { return nil }
        let json = String(trimmed[start...end])
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let satisfied = (object["satisfied"] as? Bool) ?? false
        let issues = ((object["issues"] as? [String]) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return AgentHarness.AnswerCritique(satisfied: satisfied, issues: issues)
    }

    /// Repairs a draft answer that failed verification. Returns `nil` on failure
    /// so the original draft is kept with a warning.
    func repairAnswer(
        draft: String,
        research: ResearchResult,
        issues: [String],
        settings: SettingsStore
    ) async -> String? {
        guard let engine, isReady, !issues.isEmpty else { return nil }
        let evidence = AgentHarness.evidenceText(for: research)
        let issueList = issues.map { "- \($0)" }.joined(separator: "\n")
        let system = """
        You revise a draft answer using the supplied research evidence. Fix every listed issue: use only facts, numbers, quotes, and URLs found in the evidence, cite claims with source numbers like [1], answer every part of the user's question, and remove unsupported details. If the user asked for concrete details (numbers, dates, prices, specifications, measurements, comparisons), include the exact values from the evidence and say "not available in the sources" for anything missing rather than using vague claims. Keep the answer concise and direct. Output only the revised Markdown answer.
        """
        let userPrompt = """
        User question:
        \(research.query)

        Issues to fix:
        \(issueList)

        Draft answer:
        \(draft)

        <research_evidence>
        \(evidence)
        </research_evidence>

        Revised answer:
        """
        do {
            let sampler = try SamplerConfig(topK: 40, topP: 0.9, temperature: 0.2)
            let noThinking = ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0)
            let config = ConversationConfig(
                systemMessage: Message(system, role: .system),
                initialMessages: [],
                tools: [],
                samplerConfig: sampler,
                enableToolCallStreaming: false,
                thinkingConfig: noThinking,
                automaticToolCalling: false,
                enableResponseFormat: false
            )
            let temporary = try await engine.createConversation(with: config)
            let responseText: String
            do {
                let response = try await temporary.sendMessage(
                    Message(userPrompt),
                    maxOutputTokens: max(256, effectiveMaxOutputTokens(settings: settings)),
                    thinkingConfig: noThinking
                )
                responseText = response.toString
            } catch {
                await Task.detached(priority: .userInitiated) {
                    temporary.close()
                }.value
                return nil
            }
            await Task.detached(priority: .userInitiated) {
                temporary.close()
            }.value
            let cleaned = responseText.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        } catch {
            return nil
        }
    }

    nonisolated static func cleanedRewrittenQuery(_ raw: String) -> String? {
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard var line = lines.first else { return nil }
        let prefixes = ["standalone search query:", "search query:", "query:"]
        for prefix in prefixes where line.lowercased().hasPrefix(prefix) {
            line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        line = line.replacingOccurrences(of: "**", with: "")
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.count >= 3 else { return nil }
        return String(line.prefix(220))
    }

    // MARK: Ephemeral completion (context compaction)

    /// Runs a single non-streaming, tool-free completion on a temporary
    /// conversation, then closes it. Used to summarize older turns.
    func completeEphemeral(systemPrompt: String, userPrompt: String, maxOutputTokens: Int, settings: SettingsStore) async throws -> String {
        guard let engine else { throw LLMEngineError.notReady }
        await resetConversation()
        let sampler = try SamplerConfig(topK: 40, topP: 0.9, temperature: 0.2)
        let supportsThinking = capabilities?.supportsThinking ?? false
        let noThinking = ThinkingConfig(enableThinking: false, thinkingTokenBudget: 0)
        let config = ConversationConfig(
            systemMessage: Message(systemPrompt, role: .system),
            samplerConfig: sampler,
            thinkingConfig: supportsThinking ? noThinking : nil,
            automaticToolCalling: false
        )
        let temporary = try await engine.createConversation(with: config)
        conversation = temporary
        conversationChatID = nil
        conversationSignature = nil
        do {
            let response = try await temporary.sendMessage(
                Message(userPrompt),
                maxOutputTokens: maxOutputTokens,
                thinkingConfig: supportsThinking ? noThinking : nil
            )
            let text = response.toString.trimmingCharacters(in: .whitespacesAndNewlines)
            await resetConversation()
            return text
        } catch {
            await resetConversation()
            throw error
        }
    }
}
