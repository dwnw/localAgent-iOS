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
    /// Recent conversation context used by page extraction to keep relevant
    /// columns/sections and prioritize matching table rows.
    var focusQuery: String
    /// Remaining tool-output characters available in the current turn.
    var remainingToolCharacters: Int

    init(
        provider: SearchProvider,
        braveAPIKey: String,
        tavilyAPIKey: String,
        compactModel: Bool = false,
        contextLimit: Int = 16_384,
        maxOutputTokens: Int = 2048,
        thinkingBudget: Int = 1024,
        thinkingEnabled: Bool = false,
        focusQuery: String = "",
        remainingToolCharacters: Int = 0
    ) {
        self.provider = provider
        self.braveAPIKey = braveAPIKey
        self.tavilyAPIKey = tavilyAPIKey
        self.compactModel = compactModel
        self.contextLimit = contextLimit
        self.maxOutputTokens = maxOutputTokens
        self.thinkingBudget = thinkingBudget
        self.thinkingEnabled = thinkingEnabled
        self.focusQuery = focusQuery
        self.remainingToolCharacters = remainingToolCharacters
    }
}

final class ToolConfigBox: @unchecked Sendable {
    private let lock = NSLock()
    private var config: ToolRuntimeConfig
    private var sourceNumbers: [String: Int] = [:]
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

    func updateFocusQuery(_ query: String) {
        lock.lock()
        config.focusQuery = query
        lock.unlock()
    }

    func updateRemainingToolCharacters(_ count: Int) {
        lock.lock()
        config.remainingToolCharacters = max(0, count)
        lock.unlock()
    }

    /// Seeds source numbering from earlier messages so the same URL keeps its
    /// citation number and new pages continue monotonically.
    func resetSourceNumbers(_ seeded: [String: Int]) {
        lock.lock()
        sourceNumbers = seeded
        sourceCounter = seeded.values.max() ?? 0
        lock.unlock()
    }

    func sourceNumber(for url: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        if let existing = sourceNumbers[url] {
            return existing
        }
        sourceCounter += 1
        sourceNumbers[url] = sourceCounter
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
    case search(query: String, results: [[String: String]])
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
        case .search(let query, let results):
            var rows: [Any] = []
            for row in results {
                var dictionary: [String: Any] = [:]
                for (key, value) in row {
                    dictionary[key] = Self.sanitize(value)
                }
                rows.append(dictionary)
            }
            return [
                "query": Self.sanitize(query),
                "note": "Search results are leads only and have no citable source numbers. Use webfetch on a result URL to read it and receive a citable source_number like [1].",
                "results": rows
            ]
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
        case .search(let query, let results):
            let lines = results.enumerated().map { index, row in
                let rank = row["rank"] ?? "\(index + 1)"
                let title = Self.sanitize(row["title"] ?? "")
                let url = Self.sanitize(row["url"] ?? "")
                let snippet = Self.sanitize(row["snippet"] ?? "")
                return "\(rank). \(title)\n\(url)\n\(snippet)"
            }.joined(separator: "\n\n")
            return "Search results for \"\(Self.sanitize(query))\" (ranks are not citations):\n\(lines)"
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
    let run: @Sendable ([String: Any], @escaping @Sendable (String) -> Void) async throws -> AgentToolResult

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

        let result = try await spec.run(arguments) { [bus, spec, activityID, detail, startedAt] progress in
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
        let currentYear = Calendar(identifier: .gregorian).component(.year, from: Date())
        return AgentToolSpec(
            name: "websearch",
            displayName: "Web search",
            iconName: "magnifyingglass",
            description: "Search the web using the user's selected search integration. Use this for current information beyond knowledge cutoff.\n\nThe current year is \(currentYear). Use this year when searching for recent information or current events. Returns ranked results with titles, URLs, domains and snippets; use webfetch to read the most promising URLs.",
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
                        payload: .search(query: query, results: rows),
                        resultSummary: "\(count) result\(count == 1 ? "" : "s")",
                        resultPreview: preview + "\n\nSearch results are leads only. Fetch a page with webfetch to get a citable source number.",
                        sources: [],
                        isError: false
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
                    throw CancellationError()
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
            description: "Fetch content from an HTTP or HTTPS URL and return cleaned main content as markdown (default), text, or HTML. Markdown preserves headings, lists, tables and comparison columns and prioritizes the parts relevant to the conversation.\n\nUse a more targeted tool when one is available. This tool is read-only. Results include a source_number for citing fetched pages like [1].",
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "url": {
                  "type": "string",
                  "description": "The HTTP or HTTPS URL to fetch content from."
                },
                "format": {
                  "type": "string",
                  "enum": ["text", "markdown", "html"],
                  "description": "The format to return the content in. Defaults to markdown."
                },
                "timeout": {
                  "type": "number",
                  "description": "Optional timeout in seconds (maximum: 120)."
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
                let format = PageFetchFormat(rawValue: (Self.stringArgument(args, "format") ?? "markdown").lowercased()) ?? .markdown
                let timeout = min(max(Self.intArgument(args, "timeout") ?? 30, 1), 120)
                progress("Fetching \(urlString.truncated(to: 80))…")
                let config = configBox.current()
                let contextLimit = max(2048, config.contextLimit)
                let baseMaxChars = min(14_000, max(3_000, contextLimit * 3 / 2))
                let remainingCharacters = config.remainingToolCharacters
                let maxChars = remainingCharacters > 0
                    ? max(1_200, min(baseMaxChars, remainingCharacters - 140))
                    : baseMaxChars
                let focusQuery = config.focusQuery
                let cache = ResearchCache.shared
                do {
                    let page: FetchedPage
                    if let cached = await cache.page(
                        for: urlString,
                        maxChars: maxChars,
                        format: format,
                        focusQuery: focusQuery
                    ) {
                        page = cached
                    } else {
                        page = try await PageFetcher.fetch(
                            urlString: urlString,
                            maxChars: maxChars,
                            format: format,
                            timeoutSeconds: TimeInterval(timeout),
                            focusQuery: focusQuery
                        )
                        await cache.storePage(
                            page,
                            for: urlString,
                            maxChars: maxChars,
                            format: format,
                            focusQuery: focusQuery
                        )
                    }
                    let sourceNumber = configBox.sourceNumber(for: page.url.absoluteString)
                    let content = page.text
                    let snippet = content.truncated(to: 180)
                    let source = SourceReference(
                        title: page.title,
                        url: page.url,
                        snippet: snippet.isEmpty ? nil : snippet,
                        number: sourceNumber
                    )
                    let payload = AgentToolPayload.object([
                        "source_number": "\(sourceNumber)",
                        "citation": "[\(sourceNumber)]",
                        "title": page.title,
                        "url": page.url.absoluteString,
                        "published": page.publishedDate ?? "",
                        "content_type": page.contentType,
                        "content": content
                    ])
                    return AgentToolResult(
                        payload: payload,
                        resultSummary: "\(page.title.truncated(to: 80)) · \(content.count) chars",
                        resultPreview: content,
                        sources: [source],
                        isError: false
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
                    throw CancellationError()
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
            description: "Create and update a todo list for the current session. The user sees it as your working plan.\n\nUse it proactively when a task has 3 or more distinct steps, or when the user gives several tasks or asks for a todo list. Skip it for a single simple task or a purely conversational request. When in doubt, use it.\n\n- Send the full list on every call; it replaces the previous one.\n- Mark items in_progress when you start them and completed as soon as they are actually done.\n- Only call it when the list changes.",
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "todos": {
                  "type": "array",
                  "description": "The updated todo list.",
                  "items": {
                    "type": "object",
                    "properties": {
                      "content": { "type": "string", "description": "Brief description of the task." },
                      "status": { "type": "string", "enum": ["pending", "in_progress", "completed", "cancelled"], "description": "Current status of the task: pending, in_progress, completed, cancelled." }
                    },
                    "required": ["content", "status"]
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
                if rows.isEmpty {
                    return AgentToolResult(
                        payload: .results([]),
                        resultSummary: "Todos cleared",
                        resultPreview: "Todos cleared",
                        sources: [],
                        isError: false
                    )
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
                    return "\(marker) \(row["content"] ?? "") (\(status))"
                }.joined(separator: "\n")
                let count = rows.count
                let completed = rows.filter { $0["status"] == "completed" }.count
                return AgentToolResult(
                    payload: .results(rows),
                    resultSummary: "Todos updated: \(completed)/\(count) completed",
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
                return ["content": trimmed, "status": "pending"]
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
            return ["content": trimmed, "status": status]
        }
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
