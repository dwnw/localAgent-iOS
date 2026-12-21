import Foundation
import CoreFoundation
import LiteRTLM

// MARK: - Thread-safe bridges

/// Mutable runtime configuration (search provider / API keys) read by tools at
/// execution time, so changing settings does not require rebuilding a chat.
struct ToolRuntimeConfig: Sendable {
    var provider: SearchProvider
    var braveAPIKey: String
    var tavilyAPIKey: String

    init(
        provider: SearchProvider,
        braveAPIKey: String,
        tavilyAPIKey: String
    ) {
        self.provider = provider
        self.braveAPIKey = braveAPIKey
        self.tavilyAPIKey = tavilyAPIKey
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

/// The model-facing value returned by a LocalAgent tool. Opencode tools return
/// a single text content part, so every tool payload is plain text.
enum AgentToolPayload: Sendable {
    case text(String)

    var rawValue: Any {
        switch self {
        case .text(let text):
            return Self.sanitize(text)
        }
    }

    var previewText: String {
        switch self {
        case .text(let text):
            return Self.sanitize(text)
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
            payload: .text(message),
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
/// start/finish activity events for the UI.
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
            todoWriteSpec()
        ].sorted { $0.name < $1.name }
    }

    static func makeTools(configBox: ToolConfigBox, bus: ToolEventBus) -> [any ToolProtocol] {
        makeSpecs(configBox: configBox).map { AppOpenAPITool(spec: $0, bus: bus) as any ToolProtocol }
    }

    static var toolNames: [String] {
        ["todowrite", "webfetch", "websearch"]
    }

    static let webSearchNoResults = "No search results found. Please try a different query."

    /// Opencode's websearch text output: markdown sections with an optional
    /// ISO-8601 Published line and the result content.
    static func webSearchContent(results: [SearchResult]) -> String {
        guard !results.isEmpty else { return webSearchNoResults }
        return results.map { result in
            let title = result.title.isEmpty ? result.url : result.title
            let published: String
            if let raw = result.published, let iso = iso8601String(raw) {
                published = "\nPublished: \(iso)"
            } else {
                published = ""
            }
            let body = result.snippet.isEmpty ? "" : "\n\n\(result.snippet)"
            return "## [\(title)](\(result.url))\(published)\(body)"
        }.joined(separator: "\n\n")
    }

    /// Builds the tools and runs them through LiteRT-LM's own `ToolManager` so
    /// the generated schemas are validated by the runtime before any model loads.
    static func validatedSchemaJSON(configBox: ToolConfigBox, bus: ToolEventBus) throws -> String {
        let tools = makeTools(configBox: configBox, bus: bus)
        let manager = try ToolManager(tools: tools)
        return manager.toolsJsonDescription
    }

    private static func stringArgument(_ args: [String: Any], _ key: String) -> String? {
        args[key] as? String
    }

    private static func numberArgument(_ args: [String: Any], _ key: String) -> Double? {
        guard let number = args[key] as? NSNumber else { return nil }
        // JSON booleans bridge to NSNumber; opencode's Finite schema rejects them.
        if CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() { return nil }
        return number.doubleValue
    }

    private static func prettyJSON(_ value: Any) -> String {
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(
               withJSONObject: value,
               options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
           ),
           let string = String(data: data, encoding: .utf8) {
            return string
        }
        return String(describing: value)
    }

    private static func invalidArguments(tool: String, issues: [String], args: [String: Any]) -> AgentToolResult {
        let message = """
        Invalid arguments for tool "\(tool)":
        \(issues.map { "- \($0)" }.joined(separator: "\n"))

        Arguments provided:
        \(prettyJSON(args))

        Update the arguments and call the tool again.
        """
        return .error(message)
    }

    // MARK: websearch (opencode)

    private static func webSearchSpec(configBox: ToolConfigBox) -> AgentToolSpec {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let currentYear = calendar.component(.year, from: Date())
        return AgentToolSpec(
            name: "websearch",
            displayName: "Web search",
            iconName: "magnifyingglass",
            description: """
            Search the web using the user's selected search integration. Use this for current information beyond knowledge cutoff.

            The current year is \(currentYear). Use this year when searching for recent information or current events.
            """,
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "query": {
                  "type": "string",
                  "description": "Websearch query"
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
                    return Self.invalidArguments(
                        tool: "websearch",
                        issues: ["query: Expected string"],
                        args: args
                    )
                }
                let config = configBox.current()
                let service = WebSearchService(
                    provider: config.provider,
                    braveAPIKey: config.braveAPIKey,
                    tavilyAPIKey: config.tavilyAPIKey
                )
                progress("Searching the web…")
                do {
                    let results = try await service.search(query: query, maxResults: 5)
                    let content = Self.webSearchContent(results: results)
                    let sources = results.compactMap(\.sourceReference)
                    return AgentToolResult(
                        payload: .text(content),
                        resultSummary: results.isEmpty ? "No results" : "\(results.count) result\(results.count == 1 ? "" : "s")",
                        resultPreview: content,
                        sources: sources,
                        isError: false
                    )
                } catch WebSearchError.noResults {
                    let content = Self.webSearchNoResults
                    return AgentToolResult(
                        payload: .text(content),
                        resultSummary: "No results",
                        resultPreview: content,
                        sources: [],
                        isError: false
                    )
                } catch let error as WebSearchError {
                    if case .httpStatus(_, let status) = error {
                        let message: String
                        switch status {
                        case 429:
                            message = "Web search rate limited (HTTP 429)"
                        case 401:
                            message = "Web search authentication failed (HTTP 401)"
                        default:
                            message = "Web search request failed (HTTP \(status))"
                        }
                        return .error(message)
                    }
                    return .error(error.localizedDescription)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
                    throw CancellationError()
                } catch {
                    return .error(error.localizedDescription)
                }
            }
        )
    }

    /// Formats a provider timestamp the way JavaScript's `new Date(...).toISOString()` does.
    static func iso8601String(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parsers: [ISO8601DateFormatter] = {
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            return [fractional, plain]
        }()
        var parsed: Date?
        for parser in parsers {
            if let date = parser.date(from: trimmed) {
                parsed = date
                break
            }
        }
        if parsed == nil {
            let fallback = DateFormatter()
            fallback.locale = Locale(identifier: "en_US_POSIX")
            fallback.calendar = Calendar(identifier: .gregorian)
            // JavaScript treats date-only forms as UTC and date-time forms
            // without an offset as local time.
            let formats: [(String, TimeZone)] = [
                ("yyyy-MM-dd", TimeZone(secondsFromGMT: 0) ?? .current),
                ("yyyy-MM-dd'T'HH:mm:ss", .current),
                ("yyyy-MM-dd HH:mm:ss", .current)
            ]
            for (format, timeZone) in formats {
                fallback.timeZone = timeZone
                fallback.dateFormat = format
                if let date = fallback.date(from: trimmed) {
                    parsed = date
                    break
                }
            }
        }
        guard let date = parsed else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter.string(from: date)
    }

    // MARK: webfetch (opencode)

    private static func webFetchSpec(configBox: ToolConfigBox) -> AgentToolSpec {
        AgentToolSpec(
            name: "webfetch",
            displayName: "Fetch URL",
            iconName: "doc.text.magnifyingglass",
            description: "Fetch content from an HTTP or HTTPS URL and return it as text, markdown, or HTML. Markdown is the default.\n\nUse a more targeted tool when there is one available. This tool is read-only. Large text results may be replaced with a preview while the complete output is retained in managed storage.",
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "url": {
                  "type": "string",
                  "description": "The HTTP or HTTPS URL to fetch content from"
                },
                "format": {
                  "type": "string",
                  "enum": ["text", "markdown", "html"],
                  "default": "markdown",
                  "description": "The format to return the content in. Defaults to markdown."
                },
                "timeout": {
                  "type": "number",
                  "exclusiveMinimum": 0,
                  "maximum": 120,
                  "description": "Optional timeout in seconds (maximum: 120)"
                }
              },
              "required": ["url"]
            }
            """,
            describe: { args in
                Self.stringArgument(args, "url") ?? "Reading page…"
            },
            run: { args, progress in
                var issues: [String] = []
                let urlString = Self.stringArgument(args, "url") ?? ""
                if Self.stringArgument(args, "url") == nil {
                    issues.append("url: Expected string")
                }
                let format: PageFetchFormat?
                if args["format"] == nil {
                    format = .markdown
                } else if let rawFormat = Self.stringArgument(args, "format"),
                          let parsed = PageFetchFormat(rawValue: rawFormat) {
                    format = parsed
                } else {
                    format = nil
                    issues.append("format: Expected \"text\" | \"markdown\" | \"html\"")
                }
                var timeout = PageFetcher.defaultTimeoutSeconds
                if args["timeout"] != nil {
                    if let value = Self.numberArgument(args, "timeout"), value.isFinite,
                       value > 0, value <= PageFetcher.maxTimeoutSeconds {
                        timeout = value
                    } else {
                        issues.append("timeout: Expected a finite number greater than 0 and less than or equal to 120")
                    }
                }
                guard issues.isEmpty, let format else {
                    return Self.invalidArguments(tool: "webfetch", issues: issues, args: args)
                }
                progress("Fetching \(urlString.truncated(to: 80))…")
                do {
                    let page = try await PageFetcher.fetch(
                        urlString: urlString,
                        format: format,
                        timeoutSeconds: timeout
                    )
                    let source = SourceReference(
                        title: page.title,
                        url: page.url,
                        snippet: nil
                    )
                    return AgentToolResult(
                        payload: .text(page.text),
                        resultSummary: "\(page.title.truncated(to: 80)) · \(page.text.count) chars",
                        resultPreview: page.text,
                        sources: [source],
                        isError: false
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
                    throw CancellationError()
                } catch {
                    return .error(error.localizedDescription)
                }
            }
        )
    }

    // MARK: todowrite (opencode)

    private static func todoWriteSpec() -> AgentToolSpec {
        AgentToolSpec(
            name: "todowrite",
            displayName: "Update plan",
            iconName: "checklist",
            description: "Create and update a todo list for the current session. The user sees it as your working plan.\n\nUse it proactively when a task has 3 or more distinct steps, or when the user gives several tasks or asks for a todo list. Skip it for a single simple task or a purely conversational request. When in doubt, use it.\n\n- Send the full list on every call; it replaces the previous one.\n- Mark items `in_progress` when you start them and `completed` as soon as they're actually done.\n- Only call it when the list changes.\n",
            parametersJSON: """
            {
              "type": "object",
              "properties": {
                "todos": {
                  "type": "array",
                  "description": "The updated todo list",
                  "items": {
                    "type": "object",
                    "properties": {
                      "content": { "type": "string", "description": "Brief description of the task" },
                      "status": { "type": "string", "enum": ["pending", "in_progress", "completed", "cancelled"], "description": "Current status of the task: pending, in_progress, completed, cancelled" }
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
                var issues: [String] = []
                guard let rawTodos = args["todos"] as? [Any] else {
                    return Self.invalidArguments(
                        tool: "todowrite",
                        issues: ["todos: Expected array"],
                        args: args
                    )
                }
                var rows: [[String: String]] = []
                for (index, item) in rawTodos.enumerated() {
                    guard let dict = item as? [String: Any] else {
                        issues.append("todos[\(index)]: Expected object")
                        continue
                    }
                    guard let content = dict["content"] as? String else {
                        issues.append("todos[\(index)].content: Expected string")
                        continue
                    }
                    guard let status = dict["status"] as? String,
                          ["pending", "in_progress", "completed", "cancelled"].contains(status) else {
                        issues.append("todos[\(index)].status: Expected \"pending\" | \"in_progress\" | \"completed\" | \"cancelled\"")
                        continue
                    }
                    rows.append(["content": content, "status": status])
                }
                guard issues.isEmpty else {
                    return Self.invalidArguments(tool: "todowrite", issues: issues, args: args)
                }
                let summary = Self.todoSummary(rows)
                let preview = rows.isEmpty ? "Todos cleared" : rows.map { row in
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
                return AgentToolResult(
                    payload: .text(summary),
                    resultSummary: summary,
                    resultPreview: preview,
                    sources: [],
                    isError: false
                )
            }
        )
    }

    private static func todoSummary(_ rows: [[String: String]]) -> String {
        if rows.isEmpty { return "Todos cleared" }
        func count(_ status: String) -> Int {
            rows.filter { $0["status"] == status }.count
        }
        var pieces = ["\(count("completed"))/\(rows.count) completed"]
        for status in ["in_progress", "pending", "cancelled"] {
            let value = count(status)
            if value > 0 {
                pieces.append("\(value) \(status.replacingOccurrences(of: "_", with: " "))")
            }
        }
        let counts = pieces.joined(separator: ", ")
        let active = rows.filter { $0["status"] == "in_progress" }.map { row in
            jsonString(row["content"] ?? "")
        }
        let activeSuffix = active.isEmpty ? "" : ". In progress: \(active.joined(separator: ", "))"
        return "Todos updated: \(counts)\(activeSuffix)"
    }

    private static func jsonString(_ value: String) -> String {
        var result = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: result += "\\\""
            case 0x5C: result += "\\\\"
            case 0x08: result += "\\b"
            case 0x0C: result += "\\f"
            case 0x0A: result += "\\n"
            case 0x0D: result += "\\r"
            case 0x09: result += "\\t"
            case 0x00...0x1F:
                result += String(format: "\\u%04x", scalar.value)
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        result += "\""
        return result
    }

    private static func todoRows(from value: Any?) -> [[String: String]] {
        guard let items = value as? [Any] else { return [] }
        return items.compactMap { item -> [String: String]? in
            guard let dict = item as? [String: Any],
                  let content = dict["content"] as? String,
                  let status = dict["status"] as? String,
                  ["pending", "in_progress", "completed", "cancelled"].contains(status) else {
                return nil
            }
            return ["content": content, "status": status]
        }
    }
}
