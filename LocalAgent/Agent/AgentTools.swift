import Foundation
import LiteRTLM

// MARK: - Thread-safe bridges

/// Mutable runtime configuration (search provider / API keys) read by tools at
/// execution time, so changing settings does not require rebuilding a chat.
struct ToolRuntimeConfig: Sendable {
    var provider: SearchProvider
    var braveAPIKey: String
    var tavilyAPIKey: String
    var compactModel: Bool
    var contextLimit: Int
    var maxOutputTokens: Int
    var thinkingBudget: Int
    var thinkingEnabled: Bool

    init(
        provider: SearchProvider,
        braveAPIKey: String,
        tavilyAPIKey: String,
        compactModel: Bool = false,
        contextLimit: Int = 16_384,
        maxOutputTokens: Int = 2048,
        thinkingBudget: Int = 1024,
        thinkingEnabled: Bool = false
    ) {
        self.provider = provider
        self.braveAPIKey = braveAPIKey
        self.tavilyAPIKey = tavilyAPIKey
        self.compactModel = compactModel
        self.contextLimit = contextLimit
        self.maxOutputTokens = maxOutputTokens
        self.thinkingBudget = thinkingBudget
        self.thinkingEnabled = thinkingEnabled
    }
}

final class ToolConfigBox: @unchecked Sendable {
    private let lock = NSLock()
    private var config: ToolRuntimeConfig
    private var sourceCounter = 0

    init(config: ToolRuntimeConfig) {
        self.config = config
    }

    func update(_ newConfig: ToolRuntimeConfig) {
        lock.lock()
        config = newConfig
        lock.unlock()
    }

    func current() -> ToolRuntimeConfig {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    func resetSourceCounter() {
        lock.lock()
        sourceCounter = 0
        lock.unlock()
    }

    func nextSourceNumber() -> Int {
        lock.lock()
        defer { lock.unlock() }
        sourceCounter += 1
        return sourceCounter
    }
}

/// Receives tool lifecycle events from whichever thread the runtime executes a
/// tool on and forwards them to the active generation stream.
final class ToolEventBus: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (ToolActivity) -> Void)?

    func setHandler(_ newHandler: (@Sendable (ToolActivity) -> Void)?) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    func emit(_ activity: ToolActivity) {
        lock.lock()
        let current = handler
        lock.unlock()
        current?(activity)
    }
}

// MARK: - Tool definitions

/// A structured value returned to the model. Gemma 4's template renders
/// mappings and arrays as `response:tool{key:value,...}`, so returning real
/// dictionaries/lists is read far more reliably by small models than a JSON
/// string wrapped inside a single quoted `value` field.
enum AgentToolPayload: Sendable {
    case object([String: String])
    case results([[String: String]])
    case research(
        query: String,
        searches: [String],
        aspects: [String],
        highlights: [[String: String]],
        sources: [[String: String]]
    )
    case text(String)

    var rawValue: Any {
        switch self {
        case .object(let object):
            var dictionary: [String: Any] = [:]
            for (key, value) in object {
                dictionary[key] = Self.sanitize(value)
            }
            return dictionary
        case .results(let rows):
            var array: [Any] = []
            for row in rows {
                var dictionary: [String: Any] = [:]
                for (key, value) in row {
                    dictionary[key] = Self.sanitize(value)
                }
                array.append(dictionary)
            }
            return array
        case .research(let query, let searches, let aspects, let highlights, let sources):
            var dictionary: [String: Any] = [
                "query": Self.sanitize(query),
                "searches": searches.map { Self.sanitize($0) },
                "aspects": aspects.map { Self.sanitize($0) }
            ]
            if !highlights.isEmpty {
                var highlightArray: [Any] = []
                for highlight in highlights {
                    var entry: [String: Any] = [:]
                    for (key, value) in highlight {
                        entry[key] = Self.sanitize(value)
                    }
                    highlightArray.append(entry)
                }
                dictionary["highlights"] = highlightArray
            }
            var sourceArray: [Any] = []
            for source in sources {
                var entry: [String: Any] = [:]
                for (key, value) in source {
                    entry[key] = Self.sanitize(value)
                }
                sourceArray.append(entry)
            }
            dictionary["sources"] = sourceArray
            return dictionary
        case .text(let text):
            return Self.sanitize(text)
        }
    }

    var previewText: String {
        switch self {
        case .text(let text):
            return Self.sanitize(text)
        case .object(let object):
            if let error = object["error"] { return Self.sanitize(error) }
            if let content = object["content"] { return Self.sanitize(content) }
            return object
                .sorted { $0.key < $1.key }
                .map { "\($0.key): \(Self.sanitize($0.value))" }
                .joined(separator: "\n")
        case .results(let rows):
            return rows.enumerated().map { index, row in
                let number = row["number"] ?? "\(index + 1)"
                let title = Self.sanitize(row["title"] ?? "")
                let url = Self.sanitize(row["url"] ?? "")
                let snippet = Self.sanitize(row["snippet"] ?? "")
                return "\(number). \(title)\n\(url)\n\(snippet)"
            }.joined(separator: "\n\n")
        case .research(_, let searches, let aspects, let highlights, let sources):
            var parts: [String] = []
            if !searches.isEmpty {
                let lines = searches.enumerated().map { index, query in
                    "\(index + 1). \(Self.sanitize(query))"
                }.joined(separator: "\n")
                parts.append("Planned searches:\n\(lines)")
            }
            if !aspects.isEmpty {
                parts.append("Aspects: \(aspects.map { Self.sanitize($0) }.joined(separator: ", "))")
            }
            if !highlights.isEmpty {
                let lines = highlights.map { highlight in
                    let aspect = Self.sanitize(highlight["aspect"] ?? "")
                    let source = Self.sanitize(highlight["source"] ?? "?")
                    let text = Self.sanitize(highlight["text"] ?? "")
                    return "[\(source)] \(aspect): \(text)"
                }.joined(separator: "\n")
                parts.append("Aspect highlights:\n\(lines)")
            }
            if !sources.isEmpty {
                let lines = sources.enumerated().map { index, source in
                    let number = source["number"] ?? "\(index + 1)"
                    let title = Self.sanitize(source["title"] ?? "")
                    let url = Self.sanitize(source["url"] ?? "")
                    let evidence = Self.sanitize(source["evidence"] ?? "")
                    return "\(number). \(title)\n\(url)\n\(evidence)"
                }.joined(separator: "\n\n")
                parts.append("Sources:\n\(lines)")
            }
            return parts.joined(separator: "\n\n")
        }
    }

    /// Page text must never be able to emit model control tokens or close the
    /// tool-response quoting used by the chat template.
    static func sanitize(_ value: String) -> String {
        var result = value
        let specialTokens = [
            "<|tool_response|>", "<|tool_response>", "<tool_response|>",
            "<|tool_call|>", "<|tool_call>", "<tool_call|>",
            "<|turn>", "<turn|>", "<|channel>", "<channel|>",
            "<|think|>", "<think|>", "<|\"|>", "<|"
        ]
        for token in specialTokens {
            result = result.replacingOccurrences(of: token, with: "")
        }
        return result
    }
}

struct AgentToolResult: Sendable {
    let payload: AgentToolPayload
    let resultSummary: String
    let resultPreview: String?
    let sources: [SourceReference]
    let isError: Bool

    var outputPreview: String {
        payload.previewText
    }

    static func error(_ message: String) -> AgentToolResult {
        AgentToolResult(
            payload: .object(["error": message]),
            resultSummary: "Failed",
            resultPreview: message,
            sources: [],
            isError: true
        )
    }
}

struct AgentToolSpec: Sendable {
    let name: String
    let displayName: String
    let iconName: String
    let description: String
    let parametersJSON: String
    let describe: @Sendable ([String: Any]) -> String
    let run: @Sendable ([String: Any], @escaping @Sendable (String) -> Void) async -> AgentToolResult

    var definitionJSON: String {
        var parameters: Any = ["type": "object", "properties": [String: Any]()]
        if let data = parametersJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) {
            parameters = parsed
        }
        let object: [String: Any] = [
            "name": name,
            "description": description,
            "parameters": parameters
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }
}

/// Adapts an `AgentToolSpec` to LiteRT-LM's `ToolProtocol` and emits
/// start/finish activity events for the UI. Returning a structured result
/// (instead of JSON text) lets the Gemma 4 template render proper tool-response
/// fields like `response:fetch_url{title:...,url:...,content:...}`.
struct AppOpenAPITool: ToolProtocol, Sendable {
    let spec: AgentToolSpec
    let bus: ToolEventBus

    func getToolDescriptionJsonString() -> String {
        spec.definitionJSON
    }

    func execute(arguments rawArguments: [String: Any]) async throws -> Any {
        let arguments = Self.normalizeArguments(rawArguments)
        let activityID = UUID()
        let startedAt = Date()
        let detail = spec.describe(arguments)

        bus.emit(ToolActivity(
            id: activityID,
            toolName: spec.name,
            displayName: spec.displayName,
            iconName: spec.iconName,
            detail: detail,
            status: .running,
            startedAt: startedAt
        ))

        let result = await spec.run(arguments) { [bus, spec, activityID, detail, startedAt] progress in
            bus.emit(ToolActivity(
                id: activityID,
                toolName: spec.name,
                displayName: spec.displayName,
                iconName: spec.iconName,
                detail: detail,
                status: .running,
                resultSummary: progress,
                startedAt: startedAt
            ))
        }
        let finishedAt = Date()
        let preview = result.resultPreview ?? result.outputPreview
        bus.emit(ToolActivity(
            id: activityID,
            toolName: spec.name,
            displayName: spec.displayName,
            iconName: spec.iconName,
            detail: detail,
            status: result.isError ? .failed : .succeeded,
            resultSummary: result.resultSummary,
            resultPreview: preview.truncated(to: 6000),
            sources: result.sources,
            startedAt: startedAt,
            finishedAt: finishedAt,
            duration: finishedAt.timeIntervalSince(startedAt)
        ))
        return result.payload.rawValue
    }

    static func normalizeArguments(_ arguments: [String: Any]) -> [String: Any] {
        // Some small models double-encode arguments as a JSON string.
        if arguments.count == 1, let only = arguments.values.first as? String,
           let innerData = only.data(using: .utf8),
           let inner = try? JSONSerialization.jsonObject(with: innerData) as? [String: Any] {
            return inner
        }
        return arguments
    }

    static func parseArguments(_ jsonString: String) -> [String: Any] {
        guard let data = jsonString.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return normalizeArguments(object)
    }
}

// MARK: - Toolbox

enum AgentToolbox {
    static func makeSpecs(configBox: ToolConfigBox) -> [AgentToolSpec] {
        [
            webSearchSpec(configBox: configBox),
            webFetchSpec(configBox: configBox),
            todoWriteSpec(),
            currentDateTimeSpec()
        ]
    }

    static func makeTools(configBox: ToolConfigBox, bus: ToolEventBus) -> [any ToolProtocol] {
        makeSpecs(configBox: configBox).map { AppOpenAPITool(spec: $0, bus: bus) as any ToolProtocol }
    }

    static var toolNames: [String] {
        ["websearch", "webfetch", "todowrite", "current_datetime"]
    }

    /// Builds the tools and runs them through LiteRT-LM's own `ToolManager` so
    /// the generated schemas are validated by the runtime before any model loads.
    static func validatedSchemaJSON(configBox: ToolConfigBox, bus: ToolEventBus) throws -> String {
        let tools = makeTools(configBox: configBox, bus: bus)
        let manager = try ToolManager(tools: tools)
        return manager.toolsJsonDescription
    }

    private static func stringArgument(_ args: [String: Any], _ key: String) -> String? {
        if let value = args[key] as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let value = args[key] as? NSNumber {
            return value.stringValue
        }
        return nil
    }

    private static func intArgument(_ args: [String: Any], _ key: String) -> Int? {
        if let number = args[key] as? NSNumber { return number.intValue }
        if let string = args[key] as? String { return Int(string.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    // MARK: websearch (opencode-style web search)

    private static func webSearchSpec(configBox: ToolConfigBox) -> AgentToolSpec {
        AgentToolSpec(
            name: "websearch",
            displayName: "Web search",
            iconName: "magnifyingglass",
            description: "Search the web for current information. Returns ranked results with titles, URLs, domains and snippets. Use this when you need up-to-date facts, news, prices, products, reviews, comparisons, or any information you are unsure about. After searching, use webfetch to read the most promising URLs.",
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "query": {
                  "type": "string",
                  "description": "The search query."
                },
                "max_results": {
                  "type": "integer",
                  "description": "How many results to return, from 1 to 8. Defaults to 5."
                }
              },
              "required": ["query"]
            }
            """,
            describe: { args in
                let query = Self.stringArgument(args, "query") ?? ""
                return query.isEmpty ? "Searching the web…" : query
            },
            run: { args, progress in
                guard let query = Self.stringArgument(args, "query") else {
                    return .error("websearch requires a non-empty \"query\" argument.")
                }
                let maxResults = min(max(Self.intArgument(args, "max_results") ?? 5, 1), 8)
                let config = configBox.current()
                let service = WebSearchService(
                    provider: config.provider,
                    braveAPIKey: config.braveAPIKey,
                    tavilyAPIKey: config.tavilyAPIKey
                )
                progress("Searching the web…")
                do {
                    let cache = ResearchCache.shared
                    let results: [SearchResult]
                    if let cached = await cache.searchResults(for: query, maxResults: maxResults) {
                        results = cached
                    } else {
                        results = try await service.search(query: query, maxResults: maxResults)
                        if !results.isEmpty {
                            await cache.storeSearch(results, for: query, maxResults: maxResults)
                        }
                    }
                    guard !results.isEmpty else {
                        return .error("No search results were found for \"\(query)\". Try a shorter or rephrased query.")
                    }
                    let rows: [[String: String]] = results.enumerated().map { index, result in
                        let host = URL(string: result.url)?.host?
                            .replacingOccurrences(of: "www.", with: "") ?? ""
                        return [
                            "rank": "\(index + 1)",
                            "title": result.title,
                            "url": result.url,
                            "domain": host,
                            "snippet": result.snippet
                        ]
                    }
                    let preview = rows.map { row in
                        let rank = row["rank"] ?? ""
                        let title = row["title"] ?? ""
                        let url = row["url"] ?? ""
                        let snippet = row["snippet"] ?? ""
                        return "\(rank). \(title)\n\(url)\n\(snippet)"
                    }.joined(separator: "\n\n")
                    let count = results.count
                    return AgentToolResult(
                        payload: .results(rows),
                        resultSummary: "\(count) result\(count == 1 ? "" : "s")",
                        resultPreview: preview,
                        sources: [],
                        isError: false
                    )
                } catch {
                    return .error("Web search failed: \(error.localizedDescription)")
                }
            }
        )
    }

    // MARK: webfetch (opencode-style page reader)

    private static func webFetchSpec(configBox: ToolConfigBox) -> AgentToolSpec {
        AgentToolSpec(
            name: "webfetch",
            displayName: "Fetch URL",
            iconName: "doc.text.magnifyingglass",
            description: "Fetch a public web page and read its cleaned main text, preserving tables. Use this to inspect promising search results, official documentation, specifications, or any URL returned by websearch. The result includes a source_number; cite facts from fetched pages like [1].",
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "url": {
                  "type": "string",
                  "description": "The public http(s) URL to fetch."
                }
              },
              "required": ["url"]
            }
            """,
            describe: { args in
                Self.stringArgument(args, "url") ?? "Reading page…"
            },
            run: { args, progress in
                guard let urlString = Self.stringArgument(args, "url") else {
                    return .error("webfetch requires a non-empty \"url\" argument.")
                }
                progress("Fetching \(urlString.truncated(to: 80))…")
                let config = configBox.current()
                let contextLimit = max(2048, config.contextLimit)
                let maxChars = min(7000, max(2400, contextLimit / 3))
                let cache = ResearchCache.shared
                do {
                    let page: FetchedPage
                    if let cached = await cache.page(for: urlString, maxChars: maxChars) {
                        page = cached
                    } else {
                        page = try await PageFetcher.fetch(urlString: urlString, maxChars: maxChars)
                        await cache.storePage(page, for: urlString, maxChars: maxChars)
                    }
                    let sourceNumber = configBox.nextSourceNumber()
                    let content = page.text
                    let snippet = content.truncated(to: 180)
                    let source = SourceReference(
                        title: page.title,
                        url: page.url,
                        snippet: snippet.isEmpty ? nil : snippet
                    )
                    let payload = AgentToolPayload.object([
                        "source_number": "\(sourceNumber)",
                        "title": page.title,
                        "url": page.url.absoluteString,
                        "published": page.publishedDate ?? "",
                        "content": content
                    ])
                    return AgentToolResult(
                        payload: payload,
                        resultSummary: "\(page.title.truncated(to: 80)) · \(content.count) chars",
                        resultPreview: content,
                        sources: [source],
                        isError: false
                    )
                } catch {
                    return .error("Could not fetch \(urlString): \(error.localizedDescription)")
                }
            }
        )
    }

    // MARK: todowrite (opencode-style task list)

    private static func todoWriteSpec() -> AgentToolSpec {
        AgentToolSpec(
            name: "todowrite",
            displayName: "Update plan",
            iconName: "checklist",
            description: "Create or update the task list for the current work. Use this for complex multi-step tasks to track progress and keep the approach organized. Always send the complete updated list with each task's content, status (pending, in_progress, completed, cancelled) and priority (high, medium, low).",
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "todos": {
                  "type": "array",
                  "description": "The complete updated task list.",
                  "items": {
                    "type": "object",
                    "properties": {
                      "content": { "type": "string", "description": "Task description." },
                      "status": { "type": "string", "enum": ["pending", "in_progress", "completed", "cancelled"], "description": "Current task status." },
                      "priority": { "type": "string", "enum": ["high", "medium", "low"], "description": "Task priority." }
                    },
                    "required": ["content", "status", "priority"]
                  }
                }
              },
              "required": ["todos"]
            }
            """,
            describe: { args in
                let rows = Self.todoRows(from: args["todos"])
                guard let first = rows.first?["content"], !first.isEmpty else { return "Updating plan" }
                let count = rows.count
                return "\(count) task\(count == 1 ? "" : "s") · \(first.truncated(to: 60))"
            },
            run: { args, _ in
                let rows = Self.todoRows(from: args["todos"])
                guard !rows.isEmpty else {
                    return .error("todowrite requires a non-empty \"todos\" array.")
                }
                let preview = rows.map { row in
                    let status = row["status"] ?? "pending"
                    let marker: String
                    switch status {
                    case "completed": marker = "[x]"
                    case "in_progress": marker = "[~]"
                    case "cancelled": marker = "[-]"
                    default: marker = "[ ]"
                    }
                    return "\(marker) \(row["content"] ?? "") (\(status), \(row["priority"] ?? "medium"))"
                }.joined(separator: "\n")
                let count = rows.count
                return AgentToolResult(
                    payload: .results(rows),
                    resultSummary: "\(count) task\(count == 1 ? "" : "s")",
                    resultPreview: preview,
                    sources: [],
                    isError: false
                )
            }
        )
    }

    private static func todoRows(from value: Any?) -> [[String: String]] {
        var items: [Any] = []
        if let list = value as? [Any] {
            items = list
        } else if let dict = value as? [String: Any] {
            items = [dict]
        } else if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let data = trimmed.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                items = parsed
            } else if !trimmed.isEmpty {
                items = [trimmed]
            }
        }
        return items.compactMap { item -> [String: String]? in
            if let string = item as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return ["content": trimmed, "status": "pending", "priority": "medium"]
            }
            guard let dict = item as? [String: Any] else { return nil }
            let content = (dict["content"] as? String)
                ?? (dict["task"] as? String)
                ?? (dict["title"] as? String)
                ?? ""
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let rawStatus = ((dict["status"] as? String) ?? "pending")
                .lowercased()
                .replacingOccurrences(of: " ", with: "_")
            let status: String
            switch rawStatus {
            case "completed", "done": status = "completed"
            case "in_progress", "active", "doing": status = "in_progress"
            case "cancelled", "canceled": status = "cancelled"
            default: status = "pending"
            }
            let rawPriority = ((dict["priority"] as? String) ?? "medium").lowercased()
            let priority = ["high", "medium", "low"].contains(rawPriority) ? rawPriority : "medium"
            return ["content": trimmed, "status": status, "priority": priority]
        }
    }

    // MARK: deep_research

    private static func deepResearchSpec(configBox: ToolConfigBox) -> AgentToolSpec {
        AgentToolSpec(
            name: "deep_research",
            displayName: "Deep research",
            iconName: "globe.americas.fill",
            description: "Search the live web across several sources, read the best pages and return a compact evidence packet with numbered sources. Use this for almost any question that needs current or factual information: news, prices, weather, sports, products, reviews, comparisons, recommendations, or any fact you are unsure about. For comparisons, put both items and the aspects that matter in the query (for example \"iPhone vs Samsung flagship camera battery review\"). The tool automatically searches each item separately, reads several independent pages, and returns relevant evidence passages. Base your answer only on the returned evidence, cite source numbers like [1], and say so if the evidence is missing or conflicts.",
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "query": {
                  "type": "string",
                  "description": "The user's question or topic in natural language. Include both items for comparisons."
                },
                "max_sources": {
                  "type": "integer",
                  "description": "How many independent web pages to read, from 2 to 6. Defaults to 4."
                }
              },
              "required": ["query"]
            }
            """,
            describe: { args in
                let query = Self.stringArgument(args, "query") ?? ""
                return query.isEmpty ? "Planning research…" : "“\(query)”"
            },
            run: { args, progress in
                guard let query = Self.stringArgument(args, "query") else {
                    return .error("deep_research requires a non-empty \"query\" argument.")
                }
                let maxSources = min(max(Self.intArgument(args, "max_sources") ?? 4, 2), 6)
                let config = configBox.current()
                let service = ResearchService(config: config)
                let budget = AgentHarness.evidenceBudgetCharacters(
                    contextTokens: config.contextLimit,
                    compact: config.compactModel,
                    maxOutputTokens: config.maxOutputTokens,
                    thinkingBudget: config.thinkingBudget,
                    thinkingEnabled: config.thinkingEnabled
                )
                do {
                    let result = try await service.run(
                        query: query,
                        maxSources: maxSources,
                        compact: config.compactModel,
                        evidenceBudgetCharacters: budget,
                        now: Date(),
                        onProgress: progress
                    )
                    let payload = AgentHarness.researchPayload(for: result)
                    let sourceReferences = AgentHarness.sourceReferences(for: result)
                    let sourceWord = result.sources.count == 1 ? "source" : "sources"
                    let queryWord = result.searches.count == 1 ? "query" : "queries"
                    return AgentToolResult(
                        payload: payload,
                        resultSummary: "\(result.sources.count) \(sourceWord) · \(result.searches.count) \(queryWord) · \(result.evidenceCharacters) chars",
                        resultPreview: AgentHarness.researchPreview(for: result),
                        sources: sourceReferences,
                        isError: false
                    )
                } catch {
                    return .error(error.localizedDescription)
                }
            }
        )
    }

    // MARK: current_datetime

    private static func currentDateTimeSpec() -> AgentToolSpec {
        AgentToolSpec(
            name: "current_datetime",
            displayName: "Clock",
            iconName: "clock",
            description: "Get the current local date, time, weekday and time zone on the user's device. Use this whenever an answer depends on today's date or the current time.",
            parametersJSON: """
            {
              "type": "object",
              "properties": {}
            }
            """,
            describe: { _ in "Checking the local clock" },
            run: { _, _ in
                let now = Date()
                let timeZone = TimeZone.current
                let locale = Locale(identifier: "en_US_POSIX")

                let longFormatter = DateFormatter()
                longFormatter.locale = locale
                longFormatter.timeZone = timeZone
                longFormatter.dateFormat = "EEEE, MMMM d, yyyy 'at' h:mm:ss a (zzzz)"

                let isoFormatter = ISO8601DateFormatter()
                isoFormatter.timeZone = timeZone
                isoFormatter.formatOptions = [.withInternetDateTime, .withColonSeparatorInTimeZone]

                let localTime = longFormatter.string(from: now)
                let isoTime = isoFormatter.string(from: now)
                let zone = "\(timeZone.identifier) (UTC\(timeZone.secondsFromGMT() >= 0 ? "+" : "-")\(abs(timeZone.secondsFromGMT()) / 3600)h)"
                let payload: [String: String] = [
                    "local_time": localTime,
                    "iso8601": isoTime,
                    "time_zone": zone,
                    "unix_timestamp": "\(Int(now.timeIntervalSince1970))"
                ]
                let preview = """
                Local date and time: \(localTime)
                ISO 8601: \(isoTime)
                Time zone: \(zone)
                Unix timestamp: \(Int(now.timeIntervalSince1970))
                """
                return AgentToolResult(
                    payload: .object(payload),
                    resultSummary: now.formatted(date: .abbreviated, time: .shortened),
                    resultPreview: preview,
                    sources: [],
                    isError: false
                )
            }
        )
    }
}
