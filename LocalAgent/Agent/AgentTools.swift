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

    init(
        provider: SearchProvider,
        braveAPIKey: String,
        tavilyAPIKey: String,
        compactModel: Bool = false
    ) {
        self.provider = provider
        self.braveAPIKey = braveAPIKey
        self.tavilyAPIKey = tavilyAPIKey
        self.compactModel = compactModel
    }
}

final class ToolConfigBox: @unchecked Sendable {
    private let lock = NSLock()
    private var config: ToolRuntimeConfig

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
    private static func sanitize(_ value: String) -> String {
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
            resultPreview: preview.truncated(to: 1800),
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
    static func makeTools(configBox: ToolConfigBox, bus: ToolEventBus) -> [any ToolProtocol] {
        let specs: [AgentToolSpec] = [
            deepResearchSpec(configBox: configBox),
            currentDateTimeSpec()
        ]
        return specs.map { AppOpenAPITool(spec: $0, bus: bus) as any ToolProtocol }
    }

    static var toolNames: [String] {
        ["deep_research", "current_datetime"]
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
                do {
                    let result = try await service.run(
                        query: query,
                        maxSources: maxSources,
                        compact: config.compactModel,
                        onProgress: progress
                    )
                    let rows: [[String: String]] = result.sources.map { source in
                        var row = [
                            "number": "\(source.number)",
                            "title": source.title,
                            "url": source.url,
                            "domain": source.domain,
                            "evidence": source.passages.joined(separator: "\n\n")
                        ]
                        if let published = source.published, !published.isEmpty {
                            row["published"] = published
                        }
                        return row
                    }
                    let highlights: [[String: String]] = result.highlights.map { highlight in
                        [
                            "aspect": highlight.aspect,
                            "source": "\(highlight.sourceNumber)",
                            "text": highlight.text
                        ]
                    }
                    let sourceReferences: [SourceReference] = result.sources.compactMap { source in
                        guard let url = URL(string: source.url) else { return nil }
                        return SourceReference(
                            title: source.title,
                            url: url,
                            snippet: source.passages.first.map { $0.truncated(to: 180) }
                        )
                    }
                    let payload = AgentToolPayload.research(
                        query: result.query,
                        searches: result.searches,
                        aspects: result.aspects,
                        highlights: highlights,
                        sources: rows
                    )
                    let sourceWord = result.sources.count == 1 ? "source" : "sources"
                    let queryWord = result.searches.count == 1 ? "query" : "queries"
                    return AgentToolResult(
                        payload: payload,
                        resultSummary: "\(result.sources.count) \(sourceWord) · \(result.searches.count) \(queryWord) · \(result.evidenceCharacters) chars",
                        resultPreview: payload.previewText,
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
