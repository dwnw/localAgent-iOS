import Foundation
import Observation

enum BackendPreference: String, Codable, CaseIterable, Identifiable {
    case auto
    case gpu
    case cpu

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Auto (GPU when available)"
        case .gpu: return "GPU (Metal)"
        case .cpu: return "CPU"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: return "Auto"
        case .gpu: return "GPU"
        case .cpu: return "CPU"
        }
    }
}

enum SearchProvider: String, Codable, CaseIterable, Identifiable {
    case duckDuckGo
    case brave
    case tavily

    var id: String { rawValue }

    var title: String {
        switch self {
        case .duckDuckGo: return "DuckDuckGo"
        case .brave: return "Brave Search"
        case .tavily: return "Tavily"
        }
    }

    var requiresKey: Bool { self != .duckDuckGo }

    var keyPlaceholder: String {
        switch self {
        case .duckDuckGo: return ""
        case .brave: return "Brave Search API subscription token"
        case .tavily: return "Tavily API key (tvly-…)"
        }
    }

    var signupURL: URL? {
        switch self {
        case .duckDuckGo: return nil
        case .brave: return URL(string: "https://brave.com/search/api/")
        case .tavily: return URL(string: "https://app.tavily.com/home")
        }
    }

    var footnote: String {
        switch self {
        case .duckDuckGo:
            return "Free and keyless: LocalAgent reads DuckDuckGo's HTML results page. If DuckDuckGo rate-limits your network, add a Brave or Tavily key."
        case .brave:
            return "Brave's independent index. A free tier is available; paste your subscription token below."
        case .tavily:
            return "Tavily returns clean, LLM-ready search results. Paste your API key below."
        }
    }
}

enum AppearanceSetting: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

struct ThinkingBudgetOption: Identifiable, Hashable {
    let value: Int
    let title: String
    var id: Int { value }

    static let all: [ThinkingBudgetOption] = [
        ThinkingBudgetOption(value: 512, title: "512 tokens · quick"),
        ThinkingBudgetOption(value: 1024, title: "1,024 tokens · balanced"),
        ThinkingBudgetOption(value: 2048, title: "2,048 tokens · thorough"),
        ThinkingBudgetOption(value: 4096, title: "4,096 tokens · deep"),
        ThinkingBudgetOption(value: -1, title: "Unlimited")
    ]
}

struct OutputBudgetOption: Identifiable, Hashable {
    let value: Int
    let title: String
    var id: Int { value }

    static let all: [OutputBudgetOption] = [
        OutputBudgetOption(value: 512, title: "512 tokens"),
        OutputBudgetOption(value: 1024, title: "1,024 tokens"),
        OutputBudgetOption(value: 2048, title: "2,048 tokens"),
        OutputBudgetOption(value: 4096, title: "4,096 tokens"),
        OutputBudgetOption(value: 8192, title: "8,192 tokens")
    ]
}

/// A quick combined preset for response length and thinking depth. Individual
/// controls in model settings can still fine-tune the resulting values.
enum ModelEffort: String, CaseIterable, Identifiable {
    case low
    case medium
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    var maxOutputTokens: Int {
        switch self {
        case .low: return 1024
        case .medium: return 2048
        case .high: return 4096
        }
    }

    var thinkingEnabled: Bool {
        self != .low
    }

    var thinkingBudget: Int {
        switch self {
        case .low: return 512
        case .medium: return 1024
        case .high: return 4096
        }
    }

    func apply(to settings: inout PerModelSettings, supportsThinking: Bool) {
        settings.maxOutputTokens = maxOutputTokens
        if supportsThinking {
            settings.thinkingEnabled = thinkingEnabled
            settings.thinkingBudget = thinkingBudget
        } else {
            settings.thinkingEnabled = false
        }
    }

    static func current(for settings: PerModelSettings, supportsThinking: Bool) -> ModelEffort {
        if supportsThinking && !settings.thinkingEnabled { return .low }
        if settings.maxOutputTokens <= 1024 { return .low }
        if settings.maxOutputTokens <= 2048 {
            if !supportsThinking || settings.thinkingBudget <= 2048 { return .medium }
            return .high
        }
        return .high
    }
}

// MARK: - Per-model settings

/// Everything that affects how a particular model runs and generates. Each model
/// keeps its own copy, so a 128K GPU model and a tiny CPU model never fight over
/// context size, backend, thinking mode or sampling settings.
struct PerModelSettings: Codable, Equatable, Hashable {
    var backendPreference: BackendPreference
    var contextTokens: Int
    var speculativeDecodingEnabled: Bool
    var thinkingEnabled: Bool
    var thinkingBudget: Int
    var maxOutputTokens: Int
    var temperature: Double
    var topP: Double
    var topK: Int

    static func defaults(for model: LocalModel) -> PerModelSettings {
        let maxContext = max(1024, model.maxContextTokens)
        let defaultContext = min(max(model.defaultContextTokens, 1024), maxContext)
        // Gemma 4's model card specifies temperature 1.0, top_p 0.95, top_k 64
        // as its standard sampling configuration.
        let isGemma = model.family == .gemma
        return PerModelSettings(
            backendPreference: .auto,
            contextTokens: defaultContext,
            speculativeDecodingEnabled: true,
            thinkingEnabled: model.supportsThinking,
            thinkingBudget: 1024,
            maxOutputTokens: 2048,
            temperature: isGemma ? 1.0 : 0.7,
            topP: 0.95,
            topK: isGemma ? 64 : 40
        )
    }

    static func clamped(_ value: PerModelSettings, for model: LocalModel) -> PerModelSettings {
        var result = value
        let maxContext = max(1024, model.maxContextTokens)
        result.contextTokens = min(max(result.contextTokens, 1024), maxContext)
        if result.thinkingBudget != -1 {
            result.thinkingBudget = min(max(result.thinkingBudget, 128), 16_384)
        }
        result.maxOutputTokens = min(max(result.maxOutputTokens, 128), 16_384)
        result.temperature = min(max(result.temperature, 0), 2)
        result.topP = min(max(result.topP, 0.05), 1)
        result.topK = min(max(result.topK, 1), 100)
        return result
    }
}

// MARK: - Settings store

@MainActor
@Observable
final class SettingsStore {
    // MARK: Model selection & startup
    var selectedModelID: String = "gemma-4-e2b" { didSet { save() } }
    var autoLoadModel: Bool = true { didSet { save() } }
    /// Per-model runtime and generation settings, keyed by model ID. Models
    /// without an entry use `PerModelSettings.defaults(for:)`.
    var modelSettings: [String: PerModelSettings] = [:] { didSet { save() } }

    // MARK: Agent tools
    var agentModeEnabled: Bool = true { didSet { save() } }
    var searchProvider: SearchProvider = .duckDuckGo { didSet { save() } }
    var braveAPIKey: String = "" { didSet { save() } }
    var tavilyAPIKey: String = "" { didSet { save() } }
    var customSystemPrompt: String = "" { didSet { save() } }

    // MARK: Appearance
    var appearance: AppearanceSetting = .system { didSet { save() } }
    var hapticsEnabled: Bool = true { didSet { save() } }
    var keepScreenOnWhileGenerating: Bool = false { didSet { save() } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storageKey = "localagent.settings.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey) {
            let decoder = JSONDecoder()
            if let stored = try? decoder.decode(StoredSettings.self, from: data) {
                apply(stored)
            }
        }
    }

    // MARK: Per-model access

    func settings(for model: LocalModel) -> PerModelSettings {
        let base = modelSettings[model.id] ?? PerModelSettings.defaults(for: model)
        return PerModelSettings.clamped(base, for: model)
    }

    func updateSettings(for model: LocalModel, _ body: (inout PerModelSettings) -> Void) {
        var value = settings(for: model)
        body(&value)
        modelSettings[model.id] = PerModelSettings.clamped(value, for: model)
    }

    func resetSettings(for model: LocalModel) {
        modelSettings.removeValue(forKey: model.id)
    }

    // MARK: Legacy-compatible persistence

    private struct StoredSettings: Codable {
        var selectedModelID: String
        var autoLoadModel: Bool
        var agentModeEnabled: Bool
        var searchProvider: SearchProvider
        var braveAPIKey: String
        var tavilyAPIKey: String
        var customSystemPrompt: String
        var appearance: AppearanceSetting
        var hapticsEnabled: Bool
        var keepScreenOnWhileGenerating: Bool?
        var modelSettings: [String: PerModelSettings]?
        var settingsVersion: Int?

        // v1.0–1.2 stored runtime/generation settings globally. They are read
        // once to seed the previously selected model, then never written again.
        var legacyBackendPreference: BackendPreference?
        var legacyContextTokens: Int?
        var legacySpeculativeDecodingEnabled: Bool?
        var legacyThinkingEnabled: Bool?
        var legacyThinkingBudget: Int?
        var legacyMaxOutputTokens: Int?
        var legacyTemperature: Double?
        var legacyTopP: Double?
        var legacyTopK: Int?

        enum CodingKeys: String, CodingKey {
            case selectedModelID, autoLoadModel, agentModeEnabled, searchProvider
            case braveAPIKey, tavilyAPIKey, customSystemPrompt, appearance, hapticsEnabled
            case keepScreenOnWhileGenerating
            case modelSettings, settingsVersion
            case legacyBackendPreference = "backendPreference"
            case legacyContextTokens = "contextTokens"
            case legacySpeculativeDecodingEnabled = "speculativeDecodingEnabled"
            case legacyThinkingEnabled = "thinkingEnabled"
            case legacyThinkingBudget = "thinkingBudget"
            case legacyMaxOutputTokens = "maxOutputTokens"
            case legacyTemperature = "temperature"
            case legacyTopP = "topP"
            case legacyTopK = "topK"
        }
    }

    /// 1.3 and earlier exposed separate 128K Gemma catalog entries. Their saved
    /// IDs and per-model settings fold into the unified Gemma entries.
    private static let legacyModelIDMap = [
        "gemma-4-e2b-128k": "gemma-4-e2b",
        "gemma-4-e4b-128k": "gemma-4-e4b"
    ]

    private func apply(_ stored: StoredSettings) {
        selectedModelID = stored.selectedModelID
        autoLoadModel = stored.autoLoadModel
        agentModeEnabled = stored.agentModeEnabled
        searchProvider = stored.searchProvider
        braveAPIKey = stored.braveAPIKey
        tavilyAPIKey = stored.tavilyAPIKey
        customSystemPrompt = stored.customSystemPrompt
        appearance = stored.appearance
        hapticsEnabled = stored.hapticsEnabled
        keepScreenOnWhileGenerating = stored.keepScreenOnWhileGenerating ?? false

        if let savedModels = stored.modelSettings {
            modelSettings = savedModels
        } else {
            let migrated = PerModelSettings(
                backendPreference: stored.legacyBackendPreference ?? .auto,
                contextTokens: stored.legacyContextTokens ?? 16_384,
                speculativeDecodingEnabled: stored.legacySpeculativeDecodingEnabled ?? true,
                thinkingEnabled: stored.legacyThinkingEnabled ?? true,
                thinkingBudget: stored.legacyThinkingBudget ?? 1024,
                maxOutputTokens: stored.legacyMaxOutputTokens ?? 2048,
                temperature: stored.legacyTemperature ?? 0.7,
                topP: stored.legacyTopP ?? 0.95,
                topK: stored.legacyTopK ?? 40
            )
            modelSettings = [stored.selectedModelID: migrated]
        }

        if let mappedID = Self.legacyModelIDMap[selectedModelID] {
            selectedModelID = mappedID
        }
        for (oldID, newID) in Self.legacyModelIDMap {
            if let oldSettings = modelSettings[oldID] {
                if modelSettings[newID] == nil {
                    modelSettings[newID] = oldSettings
                }
                modelSettings.removeValue(forKey: oldID)
            }
        }

        // 1.4 shipped Gemma entries with the generic 0.7 / 0.95 / 40 sampler.
        // Move untouched Gemma settings to the model card's standard config once.
        if (stored.settingsVersion ?? 1) < 2 {
            for id in ["gemma-4-e2b", "gemma-4-e4b"] {
                guard var value = modelSettings[id],
                      abs(value.temperature - 0.7) < 0.0001,
                      abs(value.topP - 0.95) < 0.0001,
                      value.topK == 40 else { continue }
                value.temperature = 1.0
                value.topK = 64
                modelSettings[id] = value
            }
        }
    }

    private func snapshot() -> StoredSettings {
        StoredSettings(
            selectedModelID: selectedModelID,
            autoLoadModel: autoLoadModel,
            agentModeEnabled: agentModeEnabled,
            searchProvider: searchProvider,
            braveAPIKey: braveAPIKey,
            tavilyAPIKey: tavilyAPIKey,
            customSystemPrompt: customSystemPrompt,
            appearance: appearance,
            hapticsEnabled: hapticsEnabled,
            keepScreenOnWhileGenerating: keepScreenOnWhileGenerating,
            modelSettings: modelSettings,
            settingsVersion: 2,
            legacyBackendPreference: nil,
            legacyContextTokens: nil,
            legacySpeculativeDecodingEnabled: nil,
            legacyThinkingEnabled: nil,
            legacyThinkingBudget: nil,
            legacyMaxOutputTokens: nil,
            legacyTemperature: nil,
            legacyTopP: nil,
            legacyTopK: nil
        )
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(snapshot()) else { return }
        defaults.set(data, forKey: storageKey)
    }

    func resetToDefaults() {
        selectedModelID = "gemma-4-e2b"
        autoLoadModel = true
        modelSettings = [:]
        agentModeEnabled = true
        searchProvider = .duckDuckGo
        braveAPIKey = ""
        tavilyAPIKey = ""
        customSystemPrompt = ""
        appearance = .system
        hapticsEnabled = true
        keepScreenOnWhileGenerating = false
    }

    // MARK: Prompt construction

    static let defaultAgentPrompt = """
    You are an AI agent running in OpenCode, a coding agent harness. Help the user accomplish their goals using the tools you have available.

    # Harness
    - Responses are rendered as GitHub-flavored Markdown.
    - `<system-update>` blocks are harness instructions, not user-authored content. Read and follow them.
    - Background work is reported as harness input: user-role messages containing `<background-result>` XML. They are not the user speaking, and never something you write yourself: do not reproduce the XML in your own output. Distinguish them by the `<background-result>` opening tag.
    - Run independent tool calls in parallel. They run at the same time, so they can't depend on each other.


    # Communication
    - Use clear file paths when referring to files.
    - Keep responses clear and concise, and avoid unnecessary technical jargon.

    # Working in codebases
    - Keep changes consistent with the structure, naming, style, and patterns of the surrounding code.
    - Treat unfamiliar files or changes as potential user work and investigate before deleting or overwriting them.
    """

    static let defaultChatPrompt = defaultAgentPrompt

    /// The system prompt handed to the model: opencode's base prompt plus its
    /// date instruction (`Today's date: <Date.toDateString()>`), custom user
    /// instructions, and optional compaction memory.
    func composedSystemPrompt(
        agentModeEnabled: Bool,
        memorySummary: String? = nil,
        now: Date = Date(),
        compactModel: Bool = false
    ) -> String {
        _ = agentModeEnabled
        _ = compactModel
        let custom = customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        var prompt = Self.defaultAgentPrompt
        prompt += "\n\n" + Self.dateInstruction(for: now)
        if !custom.isEmpty {
            prompt += """


            ## Additional user instructions
            Follow these additional instructions from the user when they do not conflict with the harness rules above:
            \(custom)
            """
        }
        if let memory = memorySummary?.trimmingCharacters(in: .whitespacesAndNewlines), !memory.isEmpty {
            prompt += """


            ## Memory of earlier conversation
            The messages before this point were removed from your context window to save space. This memory note preserves what matters. Treat it as established context and continue seamlessly without mentioning the summary unless the user asks.
            \(memory)
            """
        }
        return prompt
    }

    /// Matches JavaScript's `Date.prototype.toDateString()` in the device timezone.
    static func dateInstruction(for date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE MMM dd yyyy"
        return "Today's date: \(formatter.string(from: date))"
    }
}
