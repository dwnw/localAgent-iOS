import Foundation
import LiteRTLM

// MARK: - Thread-safe bridges

/// Mutable runtime configuration (search provider / API keys) read by tools at
/// execution time, so changing settings does not require rebuilding a chat.
struct ToolRuntimeConfig: Sendable {
    var provider: SearchProvider
    var braveAPIKey: String
    var tavilyAPIKey: String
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

struct AgentToolResult: Sendable {
    let output: String
    let resultSummary: String
    let resultPreview: String?
    let sources: [SourceReference]
    let isError: Bool

    static func error(_ message: String) -> AgentToolResult {
        let encoded: String
        if let data = try? JSONSerialization.data(withJSONObject: ["error": message], options: [.withoutEscapingSlashes]),
           let string = String(data: data, encoding: .utf8) {
            encoded = string
        } else {
            encoded = "{\"error\": \"Tool failed\"}"
        }
        return AgentToolResult(
            output: encoded,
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
    let run: @Sendable ([String: Any]) async -> AgentToolResult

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

/// Adapts an `AgentToolSpec` to LiteRT-LM's `OpenApiTool` protocol and emits
/// start/finish activity events for the UI.
struct AppOpenAPITool: OpenApiTool {
    let spec: AgentToolSpec
    let bus: ToolEventBus

    func getToolDescriptionJsonString() -> String {
        spec.definitionJSON
    }

    func execute(paramsJsonString: String) async throws -> String {
        let arguments = Self.parseArguments(paramsJsonString)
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

        let result = await spec.run(arguments)
        let finishedAt = Date()
        let preview = result.resultPreview ?? String(result.output.prefix(900))
        bus.emit(ToolActivity(
            id: activityID,
            toolName: spec.name,
            displayName: spec.displayName,
            iconName: spec.iconName,
            detail: detail,
            status: result.isError ? .failed : .succeeded,
            resultSummary: result.resultSummary,
            resultPreview: preview.truncated(to: 1200),
            sources: result.sources,
            startedAt: startedAt,
            finishedAt: finishedAt,
            duration: finishedAt.timeIntervalSince(startedAt)
        ))
        return result.output
    }

    static func parseArguments(_ jsonString: String) -> [String: Any] {
        guard let data = jsonString.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        // Some small models double-encode arguments as a JSON string.
        if object.count == 1, let only = object.values.first as? String,
           let innerData = only.data(using: .utf8),
           let inner = try? JSONSerialization.jsonObject(with: innerData) as? [String: Any] {
            return inner
        }
        return object
    }
}

// MARK: - Toolbox

enum AgentToolbox {
    static func makeTools(configBox: ToolConfigBox, bus: ToolEventBus) -> [any ToolProtocol] {
        let specs: [AgentToolSpec] = [
            webSearchSpec(configBox: configBox),
            fetchURLSpec(),
            currentDateTimeSpec()
        ]
        return specs.map { AppOpenAPITool(spec: $0, bus: bus) as any ToolProtocol }
    }

    static var toolNames: [String] {
        ["web_search", "fetch_url", "current_datetime"]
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

    private static func jsonString(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    // MARK: web_search

    private static func webSearchSpec(configBox: ToolConfigBox) -> AgentToolSpec {
        AgentToolSpec(
            name: "web_search",
            displayName: "Web search",
            iconName: "magnifyingglass",
            description: "Search the live web for current information. Returns a ranked list of results with title, URL and snippet. Use this for news, recent events, prices, weather, sports, products, or any fact you are unsure about. Follow up with fetch_url to read the most promising pages before answering detailed questions.",
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "query": {
                  "type": "string",
                  "description": "A concise, specific search query, like a person would type into a search engine."
                },
                "max_results": {
                  "type": "integer",
                  "description": "How many results to return, from 1 to 10. Defaults to 5."
                }
              },
              "required": ["query"]
            }
            """,
            describe: { args in
                let query = Self.stringArgument(args, "query") ?? ""
                return query.isEmpty ? "Preparing search…" : "“\(query)”"
            },
            run: { args in
                guard let query = Self.stringArgument(args, "query") else {
                    return .error("web_search requires a non-empty \"query\" argument.")
                }
                let maxResults = min(max(Self.intArgument(args, "max_results") ?? 5, 1), 10)
                let config = configBox.current()
                let service = WebSearchService(
                    provider: config.provider,
                    braveAPIKey: config.braveAPIKey,
                    tavilyAPIKey: config.tavilyAPIKey
                )
                do {
                    let results = try await service.search(query: query, maxResults: maxResults)
                    let payload: [[String: String]] = results.map {
                        ["title": $0.title, "url": $0.url, "snippet": $0.snippet]
                    }
                    let sources = results.compactMap { $0.sourceReference }
                    let preview = results.enumerated().map { index, result in
                        "\(index + 1). \(result.title)\n\(result.url)\n\(result.snippet)"
                    }.joined(separator: "\n\n")
                    return AgentToolResult(
                        output: Self.jsonString(payload),
                        resultSummary: "\(results.count) result\(results.count == 1 ? "" : "s") via \(config.provider.title)",
                        resultPreview: preview,
                        sources: sources,
                        isError: false
                    )
                } catch {
                    return .error(error.localizedDescription)
                }
            }
        )
    }

    // MARK: fetch_url

    private static func fetchURLSpec() -> AgentToolSpec {
        AgentToolSpec(
            name: "fetch_url",
            displayName: "Read page",
            iconName: "doc.text.magnifyingglass",
            description: "Download a public web page and return its readable text, title and final URL. Use this after web_search to read the most relevant results in full, verify details, or get exact facts. Only public http(s) pages can be read; PDFs and binary files are not supported.",
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "url": {
                  "type": "string",
                  "description": "The full http(s) URL of the page to read."
                },
                "max_chars": {
                  "type": "integer",
                  "description": "Maximum characters of extracted text to return, from 1000 to 20000. Defaults to 8000."
                }
              },
              "required": ["url"]
            }
            """,
            describe: { args in
                let url = Self.stringArgument(args, "url") ?? ""
                return url.isEmpty ? "Preparing page…" : url
            },
            run: { args in
                guard let urlString = Self.stringArgument(args, "url") else {
                    return .error("fetch_url requires a \"url\" argument.")
                }
                let maxChars = min(max(Self.intArgument(args, "max_chars") ?? 8000, 1000), 20_000)
                do {
                    let page = try await PageFetcher.fetch(urlString: urlString, maxChars: maxChars)
                    let source = SourceReference(title: page.title, url: page.url)
                    let preview = page.text.truncated(to: 800)
                    return AgentToolResult(
                        output: page.text,
                        resultSummary: "\(page.text.count) chars from \(page.url.host ?? "page")",
                        resultPreview: preview,
                        sources: [source],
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
            run: { _ in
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

                let output = """
                Local date and time: \(longFormatter.string(from: now))
                ISO 8601: \(isoFormatter.string(from: now))
                Time zone: \(timeZone.identifier) (UTC\(timeZone.secondsFromGMT() >= 0 ? "+" : "-")\(abs(timeZone.secondsFromGMT()) / 3600)h)
                Unix timestamp: \(Int(now.timeIntervalSince1970))
                """
                return AgentToolResult(
                    output: output,
                    resultSummary: now.formatted(date: .abbreviated, time: .shortened),
                    resultPreview: output,
                    sources: [],
                    isError: false
                )
            }
        )
    }
}
