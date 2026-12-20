import Foundation
import Observation
import UIKit

// MARK: - Supporting types

struct AppAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var showsModelsButton: Bool = false
}

enum AppRoute: Hashable {
    case models
    case settings
}

enum CompactionError: LocalizedError {
    case emptySummary

    var errorDescription: String? {
        switch self {
        case .emptySummary:
            return "The model returned an empty memory note."
        }
    }
}

struct CompactionLimits {
    let chunkChars: Int
    let summaryChars: Int
    let maxOutputTokens: Int
    let wordBudget: Int

    init(contextLimit: Int) {
        if contextLimit >= 65_536 {
            chunkChars = 24_000
            summaryChars = 8_000
            wordBudget = 450
            maxOutputTokens = 1000
        } else if contextLimit >= 16_384 {
            chunkChars = 12_000
            summaryChars = 6_000
            wordBudget = 350
            maxOutputTokens = 900
        } else if contextLimit >= 8_192 {
            chunkChars = 8_000
            summaryChars = 4_000
            wordBudget = 260
            maxOutputTokens = 800
        } else {
            chunkChars = 4_500
            summaryChars = 2_400
            wordBudget = 180
            maxOutputTokens = 700
        }
    }
}

enum Haptics {
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred()
    }

    static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(type)
    }
}

// MARK: - App model

@MainActor
@Observable
final class AppModel {
    // MARK: Global UI state
    /// Navigation path for the root NavigationStack. The chat is the root;
    /// Models and Settings are pushed on top of it.
    var route: [AppRoute] = []
    /// Left-side slide-over with previous chats and quick actions.
    var isChatsOpen: Bool = false
    var alert: AppAlert?
    var isGenerating: Bool = false
    var isCompacting: Bool = false
    var isStopping: Bool = false
    var compactionStatus: String?
    var isTestingSearch: Bool = false
    var isTestingResearch: Bool = false
    var isResearching: Bool = false
    var isVerifyingAnswer: Bool = false
    var researchStatus: String?
    var scrollTick: Int = 0

    // MARK: Live metrics
    var liveTokensPerSecond: Double?
    var liveContextTokens: Int?
    var liveCompletionTokens: Int = 0
    var liveFirstTokenSeconds: Double?
    var liveElapsedSeconds: Double = 0
    var liveMemoryBytes: UInt64 = 0
    var generationPhase: String?

    // MARK: Services
    let settings = SettingsStore()
    let modelManager = ModelManager.shared
    let engine = LLMEngine()
    let chatStore = ChatStore()

    @ObservationIgnored private var generationTask: Task<Void, Never>?
    @ObservationIgnored private var activeResearchTask: Task<PreResearchOutcome, Never>?
    @ObservationIgnored private var compactionTask: Task<Void, Never>?
    @ObservationIgnored private var hasBootstrapped = false
    @ObservationIgnored private var pendingEngineReset: Task<Void, Never>?
    @ObservationIgnored private var needsReloadAfterBusy = false
    @ObservationIgnored private var metricsMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var turnStartedAt: Date?
    @ObservationIgnored private var downloadBackgroundTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        normalizeModelSelection()
        startMetricsMonitor()
    }

    private func startMetricsMonitor() {
        liveMemoryBytes = ProcessMetrics.memoryUsageBytes()
        metricsMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.liveMemoryBytes = ProcessMetrics.memoryUsageBytes()
                if self.isGenerating, let started = self.turnStartedAt {
                    self.liveElapsedSeconds = Date().timeIntervalSince(started)
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// Keeps the screen awake during an active turn when the user enabled it.
    func updateScreenIdleTimer() {
        let active = isGenerating || isCompacting
        let shouldDisable = active && settings.keepScreenOnWhileGenerating
        if UIApplication.shared.isIdleTimerDisabled != shouldDisable {
            UIApplication.shared.isIdleTimerDisabled = shouldDisable
        }
    }

    /// Gives active background downloads a short execution grace period when
    /// the app leaves the foreground. The background `URLSession` keeps the
    /// transfer alive after the app is suspended; this just avoids suspending
    /// in the middle of delivering progress/finishing writes.
    func appScenePhaseChanged(active: Bool) {
        if active {
            endDownloadBackgroundTask()
            updateScreenIdleTimer()
        } else if modelManager.activeDownloadCount > 0 {
            beginDownloadBackgroundTask()
        }
    }

    private func beginDownloadBackgroundTask() {
        guard downloadBackgroundTask == .invalid else { return }
        downloadBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "LocalAgentModelDownload") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endDownloadBackgroundTask()
            }
        }
    }

    private func endDownloadBackgroundTask() {
        guard downloadBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(downloadBackgroundTask)
        downloadBackgroundTask = .invalid
    }

    // MARK: Computed state

    var allModels: [LocalModel] {
        ModelCatalog.builtIn + modelManager.importedModels
    }

    var selectedModel: LocalModel {
        if let match = allModels.first(where: { $0.id == settings.selectedModelID }) {
            return match
        }
        return ModelCatalog.builtIn[0]
    }

    var currentChat: ChatSession? {
        chatStore.currentChat
    }

    var chatsSorted: [ChatSession] {
        chatStore.sortedChats
    }

    var isBusy: Bool {
        isGenerating || isCompacting
    }

    var isSelectedModelReady: Bool {
        engine.readyModelID == selectedModel.id
    }

    var selectedModelThinkingEnabled: Bool {
        settings.settings(for: selectedModel).thinkingEnabled
    }

    /// The context window currently in effect for the selected model.
    var contextLimit: Int {
        if engine.readyModelID == selectedModel.id, engine.contextLimit > 0 {
            return engine.contextLimit
        }
        let configured = settings.settings(for: selectedModel).contextTokens
        return max(1024, min(configured, selectedModel.maxContextTokens))
    }

    /// Context sizes that make sense for a particular model.
    func contextOptions(for model: LocalModel) -> [Int] {
        if engine.readyModelID == model.id, let caps = engine.capabilities {
            if !caps.isDynamicContext, caps.maxContextTokens > 0 {
                return [caps.maxContextTokens]
            }
            let maxContext = caps.maxContextTokens > 0
                ? caps.maxContextTokens
                : max(model.maxContextTokens, engine.contextLimit)
            return Self.contextChoices(upTo: maxContext)
        }
        return Self.contextChoices(upTo: model.maxContextTokens)
    }

    var contextOptions: [Int] {
        contextOptions(for: selectedModel)
    }

    var effectiveContextSelection: Int {
        let options = contextOptions
        let configured = settings.settings(for: selectedModel).contextTokens
        if options.contains(configured) { return configured }
        if let largestNotOver = options.last(where: { $0 <= configured }) {
            return largestNotOver
        }
        return options.first ?? configured
    }

    var currentContextTokens: Int {
        guard let chat = chatStore.currentChat, chat.lastModelID == selectedModel.id else { return 0 }
        return min(chat.contextTokens, contextLimit)
    }

    var contextFraction: Double {
        let limit = max(1, contextLimit)
        return min(1, max(0, Double(currentContextTokens) / Double(limit)))
    }

    var canCompactCurrentChat: Bool {
        guard let chat = chatStore.currentChat else { return false }
        return chat.messages.contains {
            ($0.role == .user || $0.role == .assistant) && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var selectedBackendLabel: String {
        if engine.readyModelID == selectedModel.id {
            return engine.backendIsGPU ? "Metal GPU" : "CPU"
        }
        if DeviceCapabilities.isSimulator { return "CPU · Simulator" }
        switch settings.settings(for: selectedModel).backendPreference {
        case .auto, .gpu: return "Metal GPU"
        case .cpu: return "CPU"
        }
    }

    // MARK: Navigation

    func openChats() {
        isChatsOpen = true
    }

    func closeChats() {
        isChatsOpen = false
    }

    func openModels() {
        isChatsOpen = false
        if route.last != .models {
            route.append(.models)
        }
    }

    func openSettings() {
        isChatsOpen = false
        if route.last != .settings {
            route.append(.settings)
        }
    }

    static func contextChoices(upTo maxContext: Int) -> [Int] {
        let candidates = [2048, 4096, 8192, 16384, 32768, 65536, 131072].filter { $0 <= maxContext }
        if candidates.isEmpty {
            return [max(1024, maxContext)]
        }
        return candidates
    }

    // MARK: Launch & model selection

    func bootstrap() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        normalizeModelSelection()
        guard settings.autoLoadModel else { return }
        let model = selectedModel
        guard modelManager.isDownloaded(model) else { return }
        await loadSelectedModel()
    }

    private func normalizeModelSelection() {
        if !allModels.contains(where: { $0.id == settings.selectedModelID }) {
            let fallback = modelManager.downloadedModels.first ?? ModelCatalog.builtIn[0]
            settings.selectedModelID = fallback.id
        }
    }

    func selectModel(_ model: LocalModel) {
        guard !isBusy else {
            alert = AppAlert(title: "Busy right now", message: "Stop the current response or compaction before switching models.")
            return
        }
        let changed = settings.selectedModelID != model.id
        settings.selectedModelID = model.id
        if modelManager.isDownloaded(model) {
            Task { @MainActor [weak self] in await self?.loadSelectedModel() }
        } else if changed {
            scheduleEngineUnload()
        }
    }

    func loadSelectedModel(allowWhileBusy: Bool = false) async {
        if isBusy && !allowWhileBusy { return }
        await awaitPendingEngineReset()
        await normalizeSelectionForLoadedImportsIfNeeded()
        let model = selectedModel
        guard let fileURL = modelManager.downloadedFileURL(for: model) else {
            alert = AppAlert(
                title: "Model not downloaded",
                message: "Download \(model.name) first. It is a one-time download; after that the model runs entirely on-device.",
                showsModelsButton: true
            )
            return
        }
        await engine.load(model: model, fileURL: fileURL, settings: settings)
        if engine.readyModelID == model.id, engine.contextLimit > 0 {
            let current = settings.settings(for: model).contextTokens
            if current != engine.contextLimit {
                settings.updateSettings(for: model) { $0.contextTokens = engine.contextLimit }
            }
        }
        if engine.readyModelID == model.id, let chat = chatStore.currentChat, chat.lastModelID == model.id, chat.contextTokens > engine.contextLimit {
            chatStore.mutateChat(chat.id) { $0.contextTokens = 0 }
        }
    }

    private func normalizeSelectionForLoadedImportsIfNeeded() async {
        if !allModels.contains(where: { $0.id == settings.selectedModelID }) {
            normalizeModelSelection()
        }
    }

    func reloadActiveModelIfNeeded() {
        guard modelManager.isDownloaded(selectedModel) else { return }
        let isActiveOrAttempted = engine.readyModelID == selectedModel.id
            || engine.isLoading
            || engine.errorMessage != nil
        guard isActiveOrAttempted else { return }
        if isBusy {
            needsReloadAfterBusy = true
            return
        }
        needsReloadAfterBusy = false
        Task { @MainActor [weak self] in await self?.loadSelectedModel() }
    }

    func setContextTokens(_ tokens: Int) {
        let model = selectedModel
        guard tokens != settings.settings(for: model).contextTokens else { return }
        settings.updateSettings(for: model) { $0.contextTokens = tokens }
        reloadActiveModelIfNeeded()
    }

    func unloadActiveModel() async {
        guard !isBusy else {
            alert = AppAlert(title: "Busy right now", message: "Stop the current response or compaction before unloading the model.")
            return
        }
        await awaitPendingEngineReset()
        await engine.unload()
    }

    func deleteModel(_ model: LocalModel) async {
        guard !isBusy else {
            alert = AppAlert(title: "Busy right now", message: "Stop the current response or compaction before deleting a model.")
            return
        }
        await awaitPendingEngineReset()
        for chat in chatStore.chats where chat.lastModelID == model.id {
            chatStore.mutateChat(chat.id) { session in
                session.lastModelID = nil
                session.contextTokens = 0
            }
        }
        if engine.readyModelID == model.id || engine.loadState == .loading(model.id) {
            await engine.unload()
        }
        modelManager.deleteModel(model)
        settings.resetSettings(for: model)
        if settings.selectedModelID == model.id {
            let fallback = ModelCatalog.builtIn.first { modelManager.isDownloaded($0) } ?? ModelCatalog.builtIn[0]
            settings.selectedModelID = fallback.id
            if modelManager.isDownloaded(fallback) {
                await loadSelectedModel()
            } else {
                await engine.unload()
            }
        }
        chatStore.saveNow()
    }

    func importModel(from url: URL) async {
        guard !isBusy else {
            alert = AppAlert(title: "Busy right now", message: "Stop the current response before importing a model.")
            return
        }
        do {
            let model = try await modelManager.importModel(from: url)
            alert = AppAlert(
                title: "Model imported",
                message: "\(model.name) is ready. Tap “Use model” to load it on-device with \(ModelFormat.context(model.maxContextTokens)) context."
            )
        } catch {
            alert = AppAlert(title: "Import failed", message: error.localizedDescription)
        }
    }

    func resolveHuggingFaceLink(_ link: String) async throws -> HuggingFaceResolvedLink {
        try await modelManager.resolveHuggingFaceLink(link)
    }

    @discardableResult
    func beginHuggingFaceImport(resolved: HuggingFaceResolvedLink, file: HuggingFaceModelFile) throws -> LocalModel {
        guard !isBusy else { throw ModelImportError.busy }
        return try modelManager.beginHuggingFaceImport(from: resolved, file: file)
    }

    // MARK: Chats

    func newChat() {
        guard !isBusy else {
            alert = AppAlert(title: "Busy right now", message: "Stop the current response before starting a new chat.")
            return
        }
        let existing = chatStore.currentChat
        if existing?.messages.isEmpty == true {
            isChatsOpen = false
            route = []
            return
        }
        chatStore.createNewChat()
        isChatsOpen = false
        route = []
        scheduleEngineReset()
    }

    func selectChat(_ id: UUID) {
        guard !isBusy else {
            alert = AppAlert(title: "Busy right now", message: "Stop the current response before switching chats.")
            return
        }
        isChatsOpen = false
        guard id != chatStore.currentChatID else {
            route = []
            return
        }
        chatStore.selectChat(id)
        route = []
        scheduleEngineReset()
    }

    func deleteChat(_ id: UUID) {
        guard !isBusy else {
            alert = AppAlert(title: "Busy right now", message: "Stop the current response before deleting a chat.")
            return
        }
        let currentChanged = chatStore.deleteChat(id)
        if currentChanged {
            scheduleEngineReset()
        }
    }

    func renameChat(_ id: UUID, title: String) {
        chatStore.renameChat(title, for: id)
    }

    func togglePin(_ id: UUID) {
        chatStore.togglePin(id)
    }

    func clearAllChats() {
        guard !isBusy else {
            alert = AppAlert(title: "Busy right now", message: "Stop the current response before clearing chats.")
            return
        }
        chatStore.deleteAllChats()
        scheduleEngineReset()
    }

    func persistNow() {
        chatStore.saveNow()
    }

    /// Engine resets are chained so a reset triggered by switching chats can
    /// never close a conversation that a newer turn has already created.
    private func scheduleEngineReset() {
        let previous = pendingEngineReset
        pendingEngineReset = Task { @MainActor [weak self] in
            _ = await previous?.value
            guard let self else { return }
            await self.engine.resetConversation()
        }
    }

    private func scheduleEngineUnload() {
        let previous = pendingEngineReset
        pendingEngineReset = Task { @MainActor [weak self] in
            _ = await previous?.value
            guard let self else { return }
            await self.engine.unload()
        }
    }

    private func awaitPendingEngineReset() async {
        if let pending = pendingEngineReset {
            await pending.value
        }
    }

    // MARK: Sending a message

    @discardableResult
    func sendMessage(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isGenerating, !isCompacting else { return false }

        let model = selectedModel
        guard modelManager.isDownloaded(model) else {
            alert = AppAlert(
                title: "No model installed",
                message: "Download \(model.name) in the Models tab to start. It is a one-time download; after that, everything runs on-device.",
                showsModelsButton: true
            )
            return false
        }
        if chatStore.currentChat == nil {
            chatStore.createNewChat()
        }
        guard let snapshot = chatStore.currentChat else { return false }
        let chatID = snapshot.id
        if snapshot.messages.isEmpty {
            chatStore.setTitle(ChatSession.makeTitle(from: text), for: chatID)
        }
        let assistantID = UUID()
        chatStore.appendMessages([.user(text), .assistantPlaceholder(id: assistantID)], to: chatID)
        // Persist the new turn immediately so a crash mid-reply never loses the prompt.
        chatStore.saveNow()

        isGenerating = true
        isStopping = false
        generationPhase = "Loading model…"
        updateScreenIdleTimer()
        scrollTick &+= 1
        if settings.hapticsEnabled { Haptics.impact(.light) }

        generationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runTurn(engineChat: snapshot, prompt: text, assistantID: assistantID, chatID: chatID)
        }
        return true
    }

    private struct PreResearchOutcome: Sendable {
        let result: ResearchResult?
        let error: String?
        var notNeeded: Bool = false
    }

    private func runTurn(engineChat: ChatSession, prompt: String, assistantID: UUID, chatID: UUID) async {
        turnStartedAt = Date()
        liveTokensPerSecond = nil
        liveContextTokens = nil
        liveCompletionTokens = 0
        liveFirstTokenSeconds = nil
        liveElapsedSeconds = 0
        generationPhase = "Loading model…"

        defer {
            activeResearchTask?.cancel()
            activeResearchTask = nil
            isResearching = false
            isVerifyingAnswer = false
            researchStatus = nil
            generationPhase = nil
            isGenerating = false
            isStopping = false
            generationTask = nil
            updateScreenIdleTimer()
            chatStore.saveNow()
            if needsReloadAfterBusy {
                needsReloadAfterBusy = false
                reloadActiveModelIfNeeded()
            }
        }

        await awaitPendingEngineReset()
        let expectedModelID = selectedModel.id
        if engine.readyModelID != expectedModelID || !engine.isReady {
            await loadSelectedModel(allowWhileBusy: true)
        }

        guard engine.isReady, engine.readyModelID == expectedModelID else {
            if isStopping || Task.isCancelled {
                finishTurnStopped(chatID: chatID, messageID: assistantID)
            } else {
                let message = engine.errorMessage ?? "The model couldn't be loaded."
                finishTurnWithError(chatID: chatID, messageID: assistantID, rawError: message)
            }
            return
        }
        if isStopping || Task.isCancelled {
            finishTurnStopped(chatID: chatID, messageID: assistantID)
            return
        }

        var finishedNormally = false
        var finishInfo: LLMFinishInfo?

        do {
            let stream = engine.streamTurn(
                chat: engineChat,
                prompt: prompt,
                settings: settings,
                research: nil
            )
            for try await event in stream {
                switch event {
                case .tool(let activity):
                    chatStore.updateMessage(chatID: chatID, messageID: assistantID) { message in
                        message.upsertToolActivity(activity)
                    }
                    if activity.status == .running {
                        generationPhase = "Running \(activity.displayName)…"
                    } else {
                        generationPhase = "Prefilling tool results…"
                    }
                    scrollTick &+= 1
                    if settings.hapticsEnabled, activity.status != .running {
                        Haptics.impact(.light)
                    }

                case .thinking(let delta):
                    if generationPhase != "Thinking…" {
                        generationPhase = "Thinking…"
                    }
                    chatStore.updateMessage(chatID: chatID, messageID: assistantID) { message in
                        message.appendThinkingDelta(delta)
                    }
                    scrollTick &+= 1

                case .text(let delta):
                    if generationPhase != "Generating…" {
                        generationPhase = "Generating…"
                    }
                    chatStore.updateMessage(chatID: chatID, messageID: assistantID) { message in
                        message.appendTextDelta(delta)
                    }
                    scrollTick &+= 1

                case .phase(let phase):
                    generationPhase = phase
                    if phase.hasPrefix("Prefilling") {
                        liveTokensPerSecond = nil
                    }

                case .metrics(let metrics):
                    liveTokensPerSecond = metrics.tokensPerSecond
                    liveContextTokens = metrics.contextTokens
                    liveCompletionTokens = metrics.completionTokens
                    liveFirstTokenSeconds = metrics.timeToFirstToken
                    liveElapsedSeconds = metrics.elapsed

                case .finished(let info):
                    finishedNormally = true
                    finishInfo = info
                    liveTokensPerSecond = info.tokensPerSecond ?? liveTokensPerSecond
                    liveContextTokens = info.contextTokens
                    liveCompletionTokens = info.completionTokens ?? liveCompletionTokens
                    liveFirstTokenSeconds = info.timeToFirstToken ?? liveFirstTokenSeconds
                    liveElapsedSeconds = info.totalDuration
                    generationPhase = nil
                }
                // Keep the main actor responsive so phase changes and scroll
                // updates render even while tokens arrive in bursts.
                await Task.yield()
            }

            if finishedNormally, let info = finishInfo {
                finishTurnSuccess(
                    chatID: chatID,
                    messageID: assistantID,
                    modelID: expectedModelID,
                    info: info,
                    research: nil,
                    extraTrace: [],
                    remainingIssues: []
                )
            }

            if !finishedNormally {
                if isStopping || Task.isCancelled {
                    finishTurnStopped(chatID: chatID, messageID: assistantID)
                } else {
                    finishTurnWithError(chatID: chatID, messageID: assistantID, rawError: "The model stopped before finishing its response.")
                }
            }
        } catch is CancellationError {
            if isStopping || Task.isCancelled {
                finishTurnStopped(chatID: chatID, messageID: assistantID)
            } else {
                finishTurnWithError(chatID: chatID, messageID: assistantID, rawError: "The model stopped unexpectedly before finishing its response.")
            }
        } catch {
            if isStopping || Task.isCancelled {
                finishTurnStopped(chatID: chatID, messageID: assistantID)
            } else {
                finishTurnWithError(chatID: chatID, messageID: assistantID, rawError: error.localizedDescription)
            }
        }

        if settings.hapticsEnabled {
            Haptics.notify(isStopping ? .warning : .success)
        }
    }

    private static func researchConversationContext(
        history: [ChatMessage],
        previousResearch: ResearchResult?
    ) -> String {
        var lines: [String] = []
        for message in history.suffix(6) where message.role == .user || message.role == .assistant {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let label = message.role == .user ? "User" : "Assistant"
            lines.append("\(label): \(text.truncated(to: 420))")
        }
        if let previousResearch {
            var stateLines: [String] = []
            stateLines.append("Previous research question: \(previousResearch.query)")
            if !previousResearch.entities.isEmpty {
                stateLines.append("Entities: \(previousResearch.entities.joined(separator: ", "))")
            }
            if !previousResearch.aspects.isEmpty {
                stateLines.append("Focus: \(previousResearch.aspects.joined(separator: ", "))")
            }
            if !previousResearch.searches.isEmpty {
                stateLines.append("Searches already run: \(previousResearch.searches.prefix(6).joined(separator: "; "))")
            }
            if !previousResearch.sources.isEmpty {
                let titles = previousResearch.sources.prefix(4).map { "[\($0.number)] \($0.title)" }.joined(separator: "; ")
                stateLines.append("Sources already read: \(titles)")
            }
            lines.append("Previous research state:\n" + stateLines.joined(separator: "\n"))
        }
        return lines.joined(separator: "\n\n")
    }

    private func startPreResearch(
        prompt: String,
        fallbackQuery: String,
        conversationContext: String,
        previousResearch: ResearchResult?,
        chatID: UUID,
        messageID: UUID,
        activityID: UUID,
        startedAt: Date
    ) -> Task<PreResearchOutcome, Never> {
        let compact = selectedModel.id == "gemma-4-e2b"
        isResearching = true
        researchStatus = "Planning research…"
        upsertResearchActivity(
            chatID: chatID,
            messageID: messageID,
            activityID: activityID,
            status: .running,
            query: prompt,
            summary: "Planning research…",
            preview: nil,
            sources: [],
            startedAt: startedAt,
            finishedAt: nil
        )
        let runtime = settings.settings(for: selectedModel)
        let contextLimit = engine.contextLimit > 0 ? engine.contextLimit : runtime.contextTokens
        let evidenceBudget = AgentHarness.evidenceBudgetCharacters(
            contextTokens: contextLimit,
            compact: compact,
            maxOutputTokens: runtime.maxOutputTokens,
            thinkingBudget: runtime.thinkingBudget,
            thinkingEnabled: runtime.thinkingEnabled
        )
        let config = ToolRuntimeConfig(
            provider: settings.searchProvider,
            braveAPIKey: settings.braveAPIKey,
            tavilyAPIKey: settings.tavilyAPIKey,
            compactModel: compact,
            contextLimit: contextLimit,
            maxOutputTokens: runtime.maxOutputTokens,
            thinkingBudget: runtime.thinkingBudget,
            thinkingEnabled: runtime.thinkingEnabled
        )
        let service = ResearchService(config: config)
        let engine = self.engine
        let planner: @Sendable (ResearchObservation) async -> ResearchPlanStep? = { observation in
            await engine.planResearchStep(observation: observation)
        }
        let request = ResearchRequest(
            question: prompt,
            conversationContext: conversationContext,
            fallbackQuery: fallbackQuery,
            previousResearch: previousResearch,
            maxSources: compact ? 4 : 5,
            compact: compact,
            evidenceBudgetCharacters: evidenceBudget,
            now: Date(),
            autoMode: true
        )
        return Task {
            do {
                let result = try await service.run(
                    request: request,
                    onProgress: { [weak self] status in
                        Task { @MainActor [weak self] in
                            guard let self, self.isResearching else { return }
                            self.researchStatus = status
                            self.upsertResearchActivity(
                                chatID: chatID,
                                messageID: messageID,
                                activityID: activityID,
                                status: .running,
                                query: prompt,
                                summary: status,
                                preview: nil,
                                sources: [],
                                startedAt: startedAt,
                                finishedAt: nil
                            )
                        }
                    },
                    onEvent: { [weak self] event in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.appendResearchActivityEvent(
                                chatID: chatID,
                                messageID: messageID,
                                activityID: activityID,
                                event: event
                            )
                        }
                    },
                    planner: planner
                )
                return PreResearchOutcome(result: result, error: nil)
            } catch let error as ResearchError {
                if case .notNeeded = error {
                    return PreResearchOutcome(result: nil, error: nil, notNeeded: true)
                }
                return PreResearchOutcome(result: nil, error: error.localizedDescription)
            } catch is CancellationError {
                return PreResearchOutcome(result: nil, error: nil)
            } catch {
                return PreResearchOutcome(result: nil, error: error.localizedDescription)
            }
        }
    }

    private func removeResearchActivity(chatID: UUID, messageID: UUID, activityID: UUID) {
        chatStore.updateMessage(chatID: chatID, messageID: messageID) { message in
            message.toolActivities.removeAll { $0.id == activityID }
        }
        scrollTick &+= 1
    }

    private func completePreResearch(
        outcome: PreResearchOutcome,
        prompt: String,
        chatID: UUID,
        messageID: UUID,
        activityID: UUID,
        startedAt: Date,
        stopped: Bool
    ) {
        isResearching = false
        researchStatus = nil
        let finishedAt = Date()
        if let result = outcome.result, !stopped {
            let sourceWord = result.sources.count == 1 ? "source" : "sources"
            let queryWord = result.searches.count == 1 ? "query" : "queries"
            let summary = "\(result.sources.count) \(sourceWord) · \(result.searches.count) \(queryWord) · \(result.evidenceCharacters) chars"
            upsertResearchActivity(
                chatID: chatID,
                messageID: messageID,
                activityID: activityID,
                status: .succeeded,
                query: prompt,
                summary: summary,
                preview: nil,
                sources: AgentHarness.sourceReferences(for: result),
                startedAt: startedAt,
                finishedAt: finishedAt,
                trace: result.trace
            )
            if settings.hapticsEnabled { Haptics.impact(.light) }
        } else {
            let message = stopped ? "Stopped." : (outcome.error ?? "Research failed.")
            upsertResearchActivity(
                chatID: chatID,
                messageID: messageID,
                activityID: activityID,
                status: .failed,
                query: prompt,
                summary: message.truncated(to: 180),
                preview: message,
                sources: [],
                startedAt: startedAt,
                finishedAt: finishedAt
            )
        }
        scrollTick &+= 1
    }

    private func upsertResearchActivity(
        chatID: UUID,
        messageID: UUID,
        activityID: UUID,
        status: ToolActivityStatus,
        query: String,
        summary: String?,
        preview: String?,
        sources: [SourceReference],
        startedAt: Date,
        finishedAt: Date?,
        trace: [ResearchTraceEvent]? = nil
    ) {
        chatStore.updateMessage(chatID: chatID, messageID: messageID) { message in
            if let index = message.toolActivities.firstIndex(where: { $0.id == activityID }) {
                var activity = message.toolActivities[index]
                activity.status = status
                if let summary { activity.resultSummary = summary }
                if let preview { activity.resultPreview = preview }
                if !sources.isEmpty { activity.sources = sources }
                if let trace { activity.researchTrace = trace }
                activity.finishedAt = finishedAt
                if let finishedAt {
                    activity.duration = finishedAt.timeIntervalSince(activity.startedAt)
                } else {
                    activity.duration = nil
                }
                message.toolActivities[index] = activity
            } else {
                let activity = ToolActivity(
                    id: activityID,
                    toolName: "deep_research",
                    displayName: "Deep research",
                    iconName: "globe.americas.fill",
                    detail: "“\(query.truncated(to: 120))”",
                    status: status,
                    resultSummary: summary,
                    resultPreview: preview,
                    researchTrace: trace,
                    sources: sources,
                    startedAt: startedAt,
                    finishedAt: finishedAt,
                    duration: finishedAt.map { $0.timeIntervalSince(startedAt) }
                )
                message.toolActivities.append(activity)
            }
            message.mergeSources(sources)
        }
    }

    private func appendResearchActivityEvent(
        chatID: UUID,
        messageID: UUID,
        activityID: UUID,
        event: ResearchTraceEvent
    ) {
        var didChange = false
        chatStore.updateMessage(chatID: chatID, messageID: messageID) { message in
            guard let index = message.toolActivities.firstIndex(where: { $0.id == activityID }) else { return }
            var trace = message.toolActivities[index].researchTrace ?? []
            let alreadyPresent = trace.contains {
                $0.timestamp == event.timestamp && $0.phase == event.phase && $0.detail == event.detail
            }
            if !alreadyPresent {
                trace.append(event)
                message.toolActivities[index].researchTrace = trace
                didChange = true
            }
            if event.tool == "fetch_url", event.isError != true, let urlString = event.url, let url = URL(string: urlString) {
                let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedTitle = (title?.isEmpty == false ? title! : urlString)
                let reference = SourceReference(title: resolvedTitle, url: url)
                if !message.toolActivities[index].sources.contains(where: { $0.url == url }) {
                    message.toolActivities[index].sources.append(reference)
                }
                message.mergeSources([reference])
            }
        }
        if didChange {
            scrollTick &+= 1
        }
    }

    private struct AnswerRepairOutcome {
        var repaired: Bool = false
        var traceEvents: [ResearchTraceEvent] = []
        var remainingIssues: [String] = []
        var updatedResearch: ResearchResult?
    }

    private func verifyAndRepairIfNeeded(
        question: String,
        chatID: UUID,
        messageID: UUID,
        activityID: UUID,
        research: ResearchResult
    ) async -> AnswerRepairOutcome {
        var outcome = AnswerRepairOutcome()
        guard let chat = chatStore.chats.first(where: { $0.id == chatID }),
              let message = chat.messages.first(where: { $0.id == messageID }) else { return outcome }
        let draft = message.text
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !(isStopping || Task.isCancelled) else { return outcome }

        isVerifyingAnswer = true
        defer { isVerifyingAnswer = false }

        func recordTrace(
            _ phase: String,
            _ detail: String,
            tool: String? = nil,
            arguments: String? = nil,
            output: String? = nil,
            isError: Bool? = nil
        ) {
            let event = ResearchTraceEvent(
                timestamp: Date(),
                phase: phase,
                detail: detail,
                tool: tool,
                arguments: arguments,
                output: output,
                isError: isError
            )
            outcome.traceEvents.append(event)
            appendResearchActivityEvent(chatID: chatID, messageID: messageID, activityID: activityID, event: event)
        }

        var currentResearch = research
        let deterministic = AgentHarness.verifyAnswer(draft, research: currentResearch)
        var issues = deterministic.issues
        var critique: AgentHarness.AnswerCritique?
        if let result = await engine.critiqueAnswer(question: question, draft: draft, research: currentResearch) {
            critique = result
            recordTrace(
                "model-verify",
                result.summary,
                tool: "verify_answer",
                arguments: "Check draft answer against \(currentResearch.sources.count) source(s)",
                output: result.summary,
                isError: result.satisfied ? nil : true
            )
            if !result.satisfied {
                issues.append(contentsOf: result.issues.isEmpty
                    ? ["The answer does not fully satisfy the user's question or evidence."]
                    : result.issues)
            }
        }
        issues = Self.deduplicatedIssues(issues)
        let userIssues = issues
        var repairIssues = issues
        let fallbackUserIssues = userIssues.isEmpty
            ? ["Some requested details may still be missing from the sources."]
            : userIssues

        if let critique,
           critique.needsMoreResearch,
           !(isStopping || Task.isCancelled) {
            let followUpInput = critique.suggestedQueries.isEmpty
                ? critique.issues.joined(separator: "; ")
                : critique.suggestedQueries.joined(separator: " | ")
            let gapDetail = critique.suggestedQueries.isEmpty
                ? "Verifier requested more research: \(critique.issues.joined(separator: "; "))"
                : "Verifier requested more research: \(critique.suggestedQueries.joined(separator: " | "))"
            recordTrace(
                "gap-plan",
                gapDetail,
                tool: "plan_followup",
                arguments: followUpInput,
                output: "Preparing targeted follow-up research."
            )
            if let expanded = await runFollowUpResearch(
                question: question,
                research: currentResearch,
                critique: critique,
                chatID: chatID,
                messageID: messageID,
                activityID: activityID
            ) {
                let added = expanded.sources.count - currentResearch.sources.count
                currentResearch = expanded
                outcome.updatedResearch = expanded
                let detail = "Expanded evidence with \(added) additional source(s) after verification."
                recordTrace(
                    "re-research",
                    detail,
                    tool: "followup_research",
                    arguments: followUpInput.isEmpty ? "Follow-up research pass" : followUpInput,
                    output: detail
                )
                let missingNote = critique.issues.isEmpty
                    ? "Additional research was gathered after verification; rewrite the answer using the expanded evidence."
                    : "Additional research was gathered after verification; rewrite the answer using the expanded evidence and cover the missing details: \(critique.issues.joined(separator: "; "))"
                repairIssues.append(missingNote)
                repairIssues = Self.deduplicatedIssues(repairIssues)
            } else {
                recordTrace(
                    "re-research",
                    "Follow-up research did not add new sources.",
                    tool: "followup_research",
                    arguments: followUpInput.isEmpty ? "Follow-up research pass" : followUpInput,
                    output: "No additional sources were found.",
                    isError: true
                )
            }
        }

        guard !repairIssues.isEmpty else { return outcome }
        guard !(isStopping || Task.isCancelled) else {
            outcome.remainingIssues = fallbackUserIssues
            return outcome
        }
        guard let repaired = await engine.repairAnswer(
            question: question,
            draft: draft,
            research: currentResearch,
            issues: repairIssues,
            settings: settings
        ) else {
            outcome.remainingIssues = fallbackUserIssues
            recordTrace(
                "repair",
                "Repair completion unavailable; keeping draft with verification issues.",
                tool: "repair_answer",
                arguments: "Fix \(repairIssues.count) issue(s)",
                output: "Repair completion unavailable; kept draft.",
                isError: true
            )
            return outcome
        }
        guard !(isStopping || Task.isCancelled) else {
            outcome.remainingIssues = fallbackUserIssues
            return outcome
        }
        let cleaned = repaired.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            outcome.remainingIssues = fallbackUserIssues
            return outcome
        }

        var afterIssues = AgentHarness.verifyAnswer(cleaned, research: currentResearch).issues
        if let critiqueAfter = await engine.critiqueAnswer(question: question, draft: cleaned, research: currentResearch) {
            recordTrace(
                "model-verify",
                "After repair — \(critiqueAfter.summary)",
                tool: "verify_answer",
                arguments: "Re-check repaired answer",
                output: critiqueAfter.summary,
                isError: critiqueAfter.satisfied ? nil : true
            )
            if !critiqueAfter.satisfied {
                afterIssues.append(contentsOf: critiqueAfter.issues)
            }
        }
        afterIssues = Self.deduplicatedIssues(afterIssues)
        let improved = afterIssues.isEmpty || afterIssues.count < repairIssues.count
        if improved {
            chatStore.updateMessage(chatID: chatID, messageID: messageID) { message in
                message.text = cleaned
            }
            outcome.repaired = true
            outcome.remainingIssues = afterIssues
            recordTrace(
                "repair",
                "Draft answer repaired after verification.",
                tool: "repair_answer",
                arguments: "Fix \(repairIssues.count) issue(s)",
                output: "Draft repaired after verification."
            )
            scrollTick &+= 1
        } else {
            outcome.remainingIssues = userIssues.isEmpty ? afterIssues : userIssues
            recordTrace(
                "repair",
                "Repair did not improve verification; keeping original draft.",
                tool: "repair_answer",
                arguments: "Fix \(repairIssues.count) issue(s)",
                output: "Repair did not improve verification; kept original draft.",
                isError: true
            )
        }
        return outcome
    }

    private func runFollowUpResearch(
        question: String,
        research: ResearchResult,
        critique: AgentHarness.AnswerCritique,
        chatID: UUID,
        messageID: UUID,
        activityID: UUID
    ) async -> ResearchResult? {
        defer { researchStatus = nil }
        let compact = selectedModel.id == "gemma-4-e2b"
        let runtime = settings.settings(for: selectedModel)
        let contextLimit = engine.contextLimit > 0 ? engine.contextLimit : runtime.contextTokens
        let evidenceBudget = AgentHarness.evidenceBudgetCharacters(
            contextTokens: contextLimit,
            compact: compact,
            maxOutputTokens: runtime.maxOutputTokens,
            thinkingBudget: runtime.thinkingBudget,
            thinkingEnabled: runtime.thinkingEnabled
        )
        let config = ToolRuntimeConfig(
            provider: settings.searchProvider,
            braveAPIKey: settings.braveAPIKey,
            tavilyAPIKey: settings.tavilyAPIKey,
            compactModel: compact,
            contextLimit: contextLimit,
            maxOutputTokens: runtime.maxOutputTokens,
            thinkingBudget: runtime.thinkingBudget,
            thinkingEnabled: runtime.thinkingEnabled
        )
        let service = ResearchService(config: config)
        let engine = self.engine
        let planner: @Sendable (ResearchObservation) async -> ResearchPlanStep? = { observation in
            await engine.planResearchStep(observation: observation)
        }
        let issueText = critique.issues.isEmpty
            ? "The answer did not fully satisfy the question."
            : critique.issues.joined(separator: "; ")
        let suggestedLines = critique.suggestedQueries.isEmpty
            ? "(none suggested — choose targeted follow-up queries)"
            : critique.suggestedQueries.map { "- \($0)" }.joined(separator: "\n")
        let guidance = """
        The draft answer failed verification. Fill these gaps with additional web research:
        \(issueText)

        Suggested queries:
        \(suggestedLines)

        Do not repeat searches that were already run unless necessary. Focus on finding the missing details.
        """
        let suggestedQueryText = critique.suggestedQueries.joined(separator: " ")
        let fallbackQuery = suggestedQueryText.isEmpty ? question : "\(question) \(suggestedQueryText)"
        let request = ResearchRequest(
            question: question,
            conversationContext: "Existing research question: \(research.query)\nExisting focus: \(research.aspects.joined(separator: ", "))\n\n\(guidance)",
            fallbackQuery: fallbackQuery,
            previousResearch: research,
            maxSources: 3,
            compact: compact,
            evidenceBudgetCharacters: evidenceBudget,
            now: Date(),
            autoMode: false,
            maxRounds: 3,
            timeBudgetSeconds: 25
        )
        do {
            let result = try await service.run(
                request: request,
                onProgress: { [weak self] status in
                    Task { @MainActor [weak self] in
                        guard let self, self.isVerifyingAnswer else { return }
                        self.researchStatus = status
                    }
                },
                onEvent: { [weak self] event in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.appendResearchActivityEvent(
                            chatID: chatID,
                            messageID: messageID,
                            activityID: activityID,
                            event: event
                        )
                    }
                },
                planner: planner
            )
            guard result.sources.count > research.sources.count else { return nil }
            var merged = result
            merged.trace = research.trace + result.trace
            return merged
        } catch {
            return nil
        }
    }

    private static func deduplicatedIssues(_ issues: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for issue in issues {
            let trimmed = issue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private func finishTurnSuccess(
        chatID: UUID,
        messageID: UUID,
        modelID: String,
        info: LLMFinishInfo,
        research: ResearchResult?,
        extraTrace: [ResearchTraceEvent],
        remainingIssues: [String]
    ) {
        var finalText = ""
        chatStore.updateMessage(chatID: chatID, messageID: messageID) { message in
            message.isStreaming = false
            message.finishReason = info.finishReason
            message.stats = MessageStats(
                tokensPerSecond: info.tokensPerSecond,
                timeToFirstToken: info.timeToFirstToken,
                totalDuration: info.totalDuration,
                completionTokens: info.completionTokens
            )
            Self.settleRunningTools(in: &message, summary: "No result")
            let trimmedText = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if info.finishReason == "max_tokens" {
                message.notice = "This chat reached the model's context limit. Compact the conversation to condense earlier turns into memory, or start a new chat."
                message.noticeKind = .contextFull
                message.isError = trimmedText.isEmpty
            } else if info.finishReason == "max_steps" {
                message.notice = "The agent reached its maximum number of tool steps and stopped. Ask it to continue if needed."
                message.noticeKind = .warning
                message.isError = trimmedText.isEmpty
            } else if info.finishReason == "doom_loop" {
                message.notice = "The agent stopped because it repeated the same tool call too many times."
                message.noticeKind = .warning
                message.isError = trimmedText.isEmpty
            } else if trimmedText.isEmpty {
                message.isError = true
                message.noticeKind = .warning
                if message.toolActivities.isEmpty {
                    message.notice = "The model returned an empty response. Try again or rephrase your question."
                } else {
                    message.notice = "The model used tools but finished without writing an answer. Try asking it to summarize what it found."
                }
            }
            finalText = message.text
        }

        var verification: AgentHarness.AnswerVerification?
        if let research {
            let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let report = AgentHarness.verifyAnswer(trimmed, research: research)
                verification = report
                let warnings = Self.deduplicatedIssues(
                    ([report.warningMessage].compactMap { $0 } + remainingIssues)
                )
                if !warnings.isEmpty {
                    let warning = warnings.joined(separator: " ")
                    chatStore.updateMessage(chatID: chatID, messageID: messageID) { message in
                        if message.noticeKind == nil || message.noticeKind == .info {
                            message.notice = warning
                            message.noticeKind = .warning
                        } else if message.noticeKind == .warning, let existing = message.notice, !existing.isEmpty {
                            message.notice = existing + "\n\n" + warning
                        }
                    }
                }
            }
        }

        chatStore.mutateChat(chatID) { chat in
            chat.contextTokens = info.contextTokens
            chat.lastModelID = modelID
            chat.updatedAt = Date()
            if let research {
                var updated = research
                updated.trace.append(contentsOf: extraTrace)
                if let verification {
                    updated.trace.append(ResearchTraceEvent(
                        timestamp: Date(),
                        phase: "verify",
                        detail: verification.summary
                    ))
                }
                chat.researchState = updated
            }
        }
        scrollTick &+= 1
        if contextFraction >= 0.85, canCompactCurrentChat {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self,
                      !self.isBusy,
                      !self.isCompacting,
                      self.contextFraction >= 0.85,
                      self.canCompactCurrentChat else { return }
                self.compactCurrentChat()
            }
        }
    }

    private func finishTurnStopped(chatID: UUID, messageID: UUID) {
        chatStore.updateMessage(chatID: chatID, messageID: messageID) { message in
            message.isStreaming = false
            message.finishReason = "cancelled"
            Self.settleRunningTools(in: &message, summary: "Stopped")
            let trimmedText = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            message.isError = false
            if trimmedText.isEmpty {
                if message.thinking.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && message.toolActivities.isEmpty {
                    message.notice = "Stopped."
                } else {
                    message.notice = "Stopped before an answer was written."
                }
            } else {
                message.notice = "Generation stopped."
            }
            message.noticeKind = .info
        }
        scrollTick &+= 1
    }

    private func finishTurnWithError(chatID: UUID, messageID: UUID, rawError: String) {
        let friendly = Self.friendlyError(rawError)
        chatStore.updateMessage(chatID: chatID, messageID: messageID) { message in
            message.isStreaming = false
            message.finishReason = "error"
            Self.settleRunningTools(in: &message, summary: "Interrupted")
            let hasText = !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            message.isError = !hasText
            message.notice = friendly.message
            message.noticeKind = friendly.kind
        }
        scrollTick &+= 1
    }

    private static func settleRunningTools(in message: inout ChatMessage, summary: String) {
        for index in message.toolActivities.indices where message.toolActivities[index].status == .running {
            message.toolActivities[index].status = .failed
            message.toolActivities[index].resultSummary = summary
            message.toolActivities[index].finishedAt = Date()
        }
    }

    private static func friendlyError(_ raw: String) -> (message: String, kind: NoticeKind) {
        let lower = raw.lowercased()
        let short = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines).truncated(to: 300)
        if lower.contains("does not start with the previous rendered")
            || lower.contains("is shorter than the previous rendered") {
            return ("This model's chat template changed between turns, so the conversation couldn't continue. Send the message again or start a new chat.", .error)
        }
        // Match actual cancellation errors instead of any occurrence of the
        // word "cancel" (tool schemas include a "cancelled" enum value, which
        // can appear inside rendered prompt text embedded in native errors).
        if lower.contains("task cancelled")
            || lower.contains("task canceled")
            || lower.contains("cancelled:")
            || lower.contains("canceled:")
            || lower.contains("cancellationerror") {
            return ("Generation was stopped.", .info)
        }
        let mentionsLimit = lower.contains("limit") || lower.contains("exceed") || lower.contains("full") || lower.contains("too long") || lower.contains("maximum") || lower.contains("max ") || lower.contains("out of range") || lower.contains("too many") || lower.contains("overflow") || lower.contains("capacity") || lower.contains("budget")
        let mentionsContext = lower.contains("context") || lower.contains("max_num_tokens") || lower.contains("kv cache") || lower.contains("token limit") || ((lower.contains("token") || lower.contains("prompt") || lower.contains("input")) && mentionsLimit)
        if mentionsContext && mentionsLimit {
            return ("This chat has filled the model's context window. Compact the conversation to continue with a memory summary, or start a new chat.", .contextFull)
        }
        if lower.contains("memory") || lower.contains("alloc") || lower.contains("resource") || lower.contains("jetsam") {
            return ("The iPhone ran low on memory. Close other apps, or choose a smaller model or context window in Settings, then try again.", .error)
        }
        if short.isEmpty {
            return ("Something went wrong while generating. Please try again.", .error)
        }
        return ("Something went wrong while generating. \(short)", .error)
    }

    func stopCurrentWork() {
        guard isGenerating || isCompacting, !isStopping else { return }
        isStopping = true
        activeResearchTask?.cancel()
        if settings.hapticsEnabled { Haptics.impact(.medium) }
        Task { @MainActor [weak self] in
            await self?.engine.cancelCurrent()
        }
    }

    /// Retries a failed or interrupted turn: removes the error placeholder and
    /// its prompt, resets the native conversation, and sends the prompt again.
    func retryTurn(messageID: UUID) {
        guard !isBusy, let chatID = chatStore.currentChatID, let chat = chatStore.currentChat else { return }
        guard let messageIndex = chat.messages.firstIndex(where: { $0.id == messageID }), messageIndex > 0 else { return }

        let failed = chat.messages[messageIndex]
        guard failed.role == .assistant,
              failed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let kind = failed.noticeKind,
              kind == .error || kind == .warning else { return }

        let previous = chat.messages[messageIndex - 1]
        guard previous.role == .user else { return }
        let prompt = previous.text
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let model = selectedModel
        guard modelManager.isDownloaded(model) else {
            alert = AppAlert(
                title: "No model installed",
                message: "Download \(model.name) in the Models tab to try again.",
                showsModelsButton: true
            )
            return
        }
        chatStore.removeMessages(chatID: chatID, ids: [previous.id, failed.id])
        scheduleEngineReset()
        _ = sendMessage(prompt)
    }

    // MARK: Context compaction

    func compactCurrentChat() {
        guard !isGenerating, !isCompacting else { return }
        guard let chat = chatStore.currentChat else { return }
        let model = selectedModel
        guard modelManager.isDownloaded(model) else {
            alert = AppAlert(
                title: "No model installed",
                message: "Download \(model.name) first, then LocalAgent can condense long chats into memory.",
                showsModelsButton: true
            )
            return
        }
        let hasContent = chat.messages.contains {
            ($0.role == .user || $0.role == .assistant) && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard hasContent else {
            alert = AppAlert(
                title: "Nothing to compact yet",
                message: "Have a conversation first. Compaction condenses earlier turns into a compact memory note when the context window starts filling up."
            )
            return
        }

        if engine.isReady, engine.readyModelID == model.id {
            beginCompaction(chat: chat, model: model)
        } else {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.loadSelectedModel()
                guard self.engine.isReady, self.engine.readyModelID == model.id else {
                    if let error = self.engine.errorMessage {
                        self.alert = AppAlert(title: "Couldn't compact context", message: error)
                    }
                    return
                }
                guard !self.isGenerating, !self.isCompacting else { return }
                self.beginCompaction(chat: chat, model: model)
            }
        }
    }

    private func beginCompaction(chat: ChatSession, model: LocalModel) {
        isCompacting = true
        isStopping = false
        compactionStatus = "Reading conversation…"
        updateScreenIdleTimer()
        scrollTick &+= 1
        if settings.hapticsEnabled { Haptics.impact(.light) }
        compactionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runCompaction(chatSnapshot: chat, model: model)
        }
    }

    private func runCompaction(chatSnapshot: ChatSession, model: LocalModel) async {
        let chatID = chatSnapshot.id
        defer {
            isCompacting = false
            isStopping = false
            compactionStatus = nil
            compactionTask = nil
            updateScreenIdleTimer()
            chatStore.saveNow()
            if needsReloadAfterBusy {
                needsReloadAfterBusy = false
                reloadActiveModelIfNeeded()
            }
        }

        do {
            await awaitPendingEngineReset()
            let start = min(max(0, chatSnapshot.compactedThroughCount), chatSnapshot.messages.count)
            var parts: [String] = []
            for message in chatSnapshot.messages.dropFirst(start) {
                switch message.role {
                case .user:
                    let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        parts.append("User: \(text)")
                    }
                case .assistant:
                    guard message.noticeKind != .compaction else { continue }
                    let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    var entry = "Assistant: \(text)"
                    if !message.sources.isEmpty {
                        let links = message.sources.prefix(5).map { "\($0.title) (\($0.url.absoluteString))" }.joined(separator: "; ")
                        entry += "\nSources: \(links)"
                    }
                    parts.append(entry)
                case .notice:
                    continue
                }
            }
            let transcript = parts.joined(separator: "\n\n")
            guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                alert = AppAlert(
                    title: "Nothing new to compact",
                    message: "There are no new user or assistant messages since the last memory update."
                )
                return
            }

            await engine.resetConversation()
            let activeLimit = engine.contextLimit > 0 ? engine.contextLimit : settings.settings(for: selectedModel).contextTokens
            let limits = CompactionLimits(contextLimit: max(2048, activeLimit))
            let chunks = Self.chunkText(transcript, maxChars: limits.chunkChars)
            guard !chunks.isEmpty else { return }

            var summary = chatSnapshot.memorySummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let systemPrompt = Self.compactionSystemPrompt(wordBudget: limits.wordBudget)

            for (index, chunk) in chunks.enumerated() {
                if isStopping || Task.isCancelled {
                    await engine.resetConversation()
                    return
                }
                compactionStatus = chunks.count > 1 ? "Condensing \(index + 1) of \(chunks.count)…" : "Writing memory…"
                let userPrompt = """
                EXISTING MEMORY:
                \(summary.isEmpty ? "(none)" : summary)

                NEW CONVERSATION EXCERPT:
                \(chunk)

                Updated memory note:
                """
                let updated = try await engine.completeEphemeral(
                    systemPrompt: systemPrompt,
                    userPrompt: userPrompt,
                    maxOutputTokens: limits.maxOutputTokens,
                    settings: settings
                )
                let cleaned = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { throw CompactionError.emptySummary }
                summary = cleaned.count > limits.summaryChars ? cleaned.truncated(to: limits.summaryChars) : cleaned
            }

            if isStopping || Task.isCancelled {
                await engine.resetConversation()
                return
            }

            let notice = ChatMessage.compactionNotice(summary: summary)
            chatStore.mutateChat(chatID) { chat in
                chat.messages.append(notice)
                chat.memorySummary = summary
                chat.compactedThroughCount = chat.messages.count
                chat.contextTokens = 0
                chat.memoryUpdatedAt = Date()
                chat.updatedAt = Date()
            }
            await engine.resetConversation()
            scrollTick &+= 1
            if settings.hapticsEnabled { Haptics.notify(.success) }
        } catch is CancellationError {
            await engine.resetConversation()
        } catch {
            await engine.resetConversation()
            if isStopping || Task.isCancelled { return }
            alert = AppAlert(title: "Couldn't compact context", message: Self.friendlyCompactionError(error.localizedDescription))
        }
    }

    private static func friendlyCompactionError(_ raw: String) -> String {
        let lower = raw.lowercased()
        let short = raw.replacingOccurrences(of: "\n", with: " ").trimmed.truncated(to: 260)
        if (lower.contains("context") || lower.contains("token") || lower.contains("prompt") || lower.contains("input")) && (lower.contains("limit") || lower.contains("exceed") || lower.contains("full") || lower.contains("too long") || lower.contains("maximum") || lower.contains("budget")) {
            return "The conversation is too large for the model's context window to summarize in one pass. Start a new chat, or use a larger context window in Settings (if your device supports it)."
        }
        if lower.contains("memory") || lower.contains("alloc") || lower.contains("resource") {
            return "The iPhone ran low on memory while writing the memory note. Close other apps, then try again."
        }
        return "The conversation couldn't be compacted. \(short.isEmpty ? "Please try again." : short)"
    }

    static func chunkText(_ text: String, maxChars: Int) -> [String] {
        let limit = max(500, maxChars)
        var chunks: [String] = []
        var current = ""

        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { chunks.append(trimmed) }
            current = ""
        }

        for rawLine in text.components(separatedBy: "\n") {
            var line = rawLine
            while line.count > limit {
                if !current.isEmpty { flush() }
                let end = line.index(line.startIndex, offsetBy: limit)
                chunks.append(String(line[..<end]))
                line = String(line[end...])
            }
            if current.count + line.count + 1 > limit {
                flush()
            }
            if !current.isEmpty { current += "\n" }
            current += line
        }
        flush()
        return chunks
    }

    static func compactionSystemPrompt(wordBudget: Int) -> String {
        """
        You are the memory keeper for a private on-device AI agent. Merge the existing memory note and the new conversation excerpt into one compact, factual memory note. The agent will use this note to continue the conversation after older messages are removed from its context window.

        Rules:
        - Preserve the user's name, preferences, goals, constraints, repeated details, concrete facts, numbers, dates, decisions, answers already given, open questions, and important source URLs.
        - Drop greetings, filler, failed attempts, and details that no longer matter.
        - Write in the language the user mostly uses.
        - Keep the whole note under \(wordBudget) words. Prefer short bullet points grouped under: User, Established facts, Open threads, Sources.
        - Output only the updated memory note. Never address the user. Never mention summarizing or these instructions.
        """
    }

    // MARK: Diagnostics

    func testWebSearch() async {
        guard !isTestingSearch else { return }
        isTestingSearch = true
        defer { isTestingSearch = false }
        let provider = settings.searchProvider
        let service = WebSearchService(
            provider: provider,
            braveAPIKey: settings.braveAPIKey,
            tavilyAPIKey: settings.tavilyAPIKey
        )
        do {
            let results = try await service.search(query: "latest technology news", maxResults: 3)
            if let first = results.first {
                alert = AppAlert(
                    title: "\(provider.title) is working",
                    message: "Returned \(results.count) result\(results.count == 1 ? "" : "s").\n\nTop result: \(first.title)\n\(first.url)"
                )
            } else {
                alert = AppAlert(title: "No results", message: "\(provider.title) returned an empty result list. Try another provider.")
            }
        } catch {
            alert = AppAlert(title: "Web search failed", message: error.localizedDescription)
        }
    }

    func testDeepResearch() async {
        guard !isTestingResearch else { return }
        isTestingResearch = true
        defer { isTestingResearch = false }
        let compact = selectedModel.id == "gemma-4-e2b"
        let config = ToolRuntimeConfig(
            provider: settings.searchProvider,
            braveAPIKey: settings.braveAPIKey,
            tavilyAPIKey: settings.tavilyAPIKey,
            compactModel: compact
        )
        let service = ResearchService(config: config)
        let engineRef = self.engine
        let planner: (@Sendable (ResearchObservation) async -> ResearchPlanStep?)?
        if engineRef.isReady {
            planner = { observation in await engineRef.planResearchStep(observation: observation) }
        } else {
            planner = nil
        }
        do {
            let result = try await service.run(
                query: "iPhone vs Samsung latest flagship camera battery review",
                maxSources: 3,
                compact: compact,
                planner: planner
            )
            let queries = result.searches.enumerated().map { index, query in
                "\(index + 1). \(query)"
            }.joined(separator: "\n")
            let sources = result.sources.map { source in
                "\(source.number). \(source.title) — \(source.domain)"
            }.joined(separator: "\n")
            let highlight = result.highlights.first.map { highlight in
                "[\(highlight.aspect)] \(highlight.text.truncated(to: 220))"
            } ?? "No aspect highlights extracted."
            let trace = result.trace.map { "[\($0.phase)] \($0.detail)" }.joined(separator: "\n").truncated(to: 700)
            alert = AppAlert(
                title: "Deep research is working",
                message: "Ran \(result.searches.count) searches, read \(result.sources.count) sources and extracted \(result.evidenceCharacters) characters of evidence with \(result.highlights.count) aspect highlights.\n\nSearches:\n\(queries)\n\nSources:\n\(sources)\n\nTrace:\n\(trace)\n\nExample highlight:\n\(highlight)"
            )
        } catch {
            alert = AppAlert(
                title: "Deep research failed",
                message: error.localizedDescription
            )
        }
    }

    func handleMemoryWarning() {
        guard !isBusy else { return }
        guard engine.isReady || engine.isLoading else { return }
        let wasReady = engine.isReady
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.awaitPendingEngineReset()
            await self.engine.unload()
            if wasReady {
                self.alert = AppAlert(
                    title: "Model unloaded to free memory",
                    message: "iOS reported memory pressure, so LocalAgent released the model. Tap Load on the Chat or Models screen to bring it back."
                )
            }
        }
    }

    func resetSettings() {
        guard !isBusy else {
            alert = AppAlert(title: "Busy right now", message: "Stop the current response before resetting settings.")
            return
        }
        settings.resetToDefaults()
        normalizeModelSelection()
        if modelManager.isDownloaded(selectedModel) {
            Task { @MainActor [weak self] in await self?.loadSelectedModel() }
        } else {
            scheduleEngineUnload()
        }
    }
}
