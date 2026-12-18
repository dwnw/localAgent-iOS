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

@MainActor
@Observable
final class SettingsStore {
    // MARK: Model & runtime
    var selectedModelID: String = "gemma-4-e2b" { didSet { save() } }
    var autoLoadModel: Bool = true { didSet { save() } }
    var backendPreference: BackendPreference = .auto { didSet { save() } }
    var contextTokens: Int = 16_384 { didSet { save() } }
    var speculativeDecodingEnabled: Bool = true { didSet { save() } }

    // MARK: Generation
    var agentModeEnabled: Bool = true { didSet { save() } }
    var thinkingEnabled: Bool = true { didSet { save() } }
    var thinkingBudget: Int = 1024 { didSet { save() } }
    var maxOutputTokens: Int = 2048 { didSet { save() } }
    var temperature: Double = 0.7 { didSet { save() } }
    var topP: Double = 0.95 { didSet { save() } }
    var topK: Int = 40 { didSet { save() } }

    // MARK: Agent tools
    var searchProvider: SearchProvider = .duckDuckGo { didSet { save() } }
    var braveAPIKey: String = "" { didSet { save() } }
    var tavilyAPIKey: String = "" { didSet { save() } }
    var customSystemPrompt: String = "" { didSet { save() } }

    // MARK: Appearance
    var appearance: AppearanceSetting = .system { didSet { save() } }
    var hapticsEnabled: Bool = true { didSet { save() } }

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

    private struct StoredSettings: Codable {
        var selectedModelID: String
        var autoLoadModel: Bool
        var backendPreference: BackendPreference
        var contextTokens: Int
        var speculativeDecodingEnabled: Bool
        var agentModeEnabled: Bool
        var thinkingEnabled: Bool
        var thinkingBudget: Int
        var maxOutputTokens: Int
        var temperature: Double
        var topP: Double
        var topK: Int
        var searchProvider: SearchProvider
        var braveAPIKey: String
        var tavilyAPIKey: String
        var customSystemPrompt: String
        var appearance: AppearanceSetting
        var hapticsEnabled: Bool
    }

    private func apply(_ stored: StoredSettings) {
        selectedModelID = stored.selectedModelID
        autoLoadModel = stored.autoLoadModel
        backendPreference = stored.backendPreference
        contextTokens = stored.contextTokens
        speculativeDecodingEnabled = stored.speculativeDecodingEnabled
        agentModeEnabled = stored.agentModeEnabled
        thinkingEnabled = stored.thinkingEnabled
        thinkingBudget = stored.thinkingBudget
        maxOutputTokens = stored.maxOutputTokens
        temperature = stored.temperature
        topP = stored.topP
        topK = stored.topK
        searchProvider = stored.searchProvider
        braveAPIKey = stored.braveAPIKey
        tavilyAPIKey = stored.tavilyAPIKey
        customSystemPrompt = stored.customSystemPrompt
        appearance = stored.appearance
        hapticsEnabled = stored.hapticsEnabled
    }

    private func snapshot() -> StoredSettings {
        StoredSettings(
            selectedModelID: selectedModelID,
            autoLoadModel: autoLoadModel,
            backendPreference: backendPreference,
            contextTokens: contextTokens,
            speculativeDecodingEnabled: speculativeDecodingEnabled,
            agentModeEnabled: agentModeEnabled,
            thinkingEnabled: thinkingEnabled,
            thinkingBudget: thinkingBudget,
            maxOutputTokens: maxOutputTokens,
            temperature: temperature,
            topP: topP,
            topK: topK,
            searchProvider: searchProvider,
            braveAPIKey: braveAPIKey,
            tavilyAPIKey: tavilyAPIKey,
            customSystemPrompt: customSystemPrompt,
            appearance: appearance,
            hapticsEnabled: hapticsEnabled
        )
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(snapshot()) else { return }
        defaults.set(data, forKey: storageKey)
    }

    func resetToDefaults() {
        selectedModelID = "gemma-4-e2b"
        autoLoadModel = true
        backendPreference = .auto
        contextTokens = 16_384
        speculativeDecodingEnabled = true
        agentModeEnabled = true
        thinkingEnabled = true
        thinkingBudget = 1024
        maxOutputTokens = 2048
        temperature = 0.7
        topP = 0.95
        topK = 40
        searchProvider = .duckDuckGo
        braveAPIKey = ""
        tavilyAPIKey = ""
        customSystemPrompt = ""
        appearance = .system
        hapticsEnabled = true
    }

    // MARK: Prompt construction

    static let defaultAgentPrompt = """
    You are LocalAgent, a private AI agent running entirely on the user's iPhone or iPad. You combine careful reasoning with live web tools when they are available.

    How to work:
    - Use web_search for current events, prices, weather, sports, products, people in the news, or any fact that may have changed or that you are unsure about. Search before answering instead of guessing.
    - Use fetch_url to read a promising search result in full when snippets are too short, when the question needs exact details, or when sources disagree. Prefer primary and reputable sources.
    - Use current_datetime whenever the answer depends on today's date, the day of the week, or elapsed time.
    - Chain tools when needed: search, read the best pages, then answer. Do not ask the user for permission before using a tool.
    - Base your answer on what you find. Never invent facts, quotes, statistics, or URLs. If tools fail or sources disagree, say so plainly.
    - Cite web sources inline with bracketed numbers like [1] or [2], and finish with a short "Sources" section that links each source with markdown.
    - Match the user's language and desired level of detail. Be clear, direct, and well organized. Avoid filler and repetition.
    """

    static let defaultChatPrompt = """
    You are LocalAgent, a private AI assistant running entirely on the user's iPhone or iPad. No cloud service is used for inference.

    Answer clearly and directly in the user's language. Match the user's desired level of detail. If you are unsure about a fact, say so rather than inventing details. Format longer answers with short paragraphs or bullet points when that makes them easier to read.
    """

    /// The system prompt handed to the model. The current date is always appended
    /// so small local models do not have to guess it.
    func composedSystemPrompt(agentModeEnabled: Bool, memorySummary: String? = nil, now: Date = Date()) -> String {
        let custom = customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String
        if !custom.isEmpty {
            base = custom
        } else {
            base = agentModeEnabled ? Self.defaultAgentPrompt : Self.defaultChatPrompt
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE, MMMM d, yyyy 'at' h:mm a (zzzz)"
        let dateLine = "\n\nCurrent date and time on the user's device: \(formatter.string(from: now))."

        var prompt = base + dateLine
        if let memory = memorySummary?.trimmingCharacters(in: .whitespacesAndNewlines), !memory.isEmpty {
            prompt += """


            ## Memory of earlier conversation
            The messages before this point were removed from your context window to save space. This memory note preserves what matters. Treat it as established context and continue seamlessly without mentioning the summary unless the user asks.
            \(memory)
            """
        }
        return prompt
    }
}
