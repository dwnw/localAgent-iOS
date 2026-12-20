import Foundation

// MARK: - Search results

struct SearchResult: Codable, Hashable, Sendable {
    let title: String
    let url: String
    let snippet: String

    var sourceReference: SourceReference? {
        guard let parsed = URLSafety.normalizedPublicURL(from: url) else { return nil }
        return SourceReference(title: title, url: parsed, snippet: snippet.isEmpty ? nil : snippet)
    }
}

enum WebSearchError: LocalizedError {
    case emptyQuery
    case missingKey(String)
    case requestFailed(String)
    case noResults(String)

    var errorDescription: String? {
        switch self {
        case .emptyQuery:
            return "The search query was empty."
        case .missingKey(let provider):
            return "\(provider) needs an API key. Add one in Settings → Agent, or switch to DuckDuckGo."
        case .requestFailed(let message):
            return message
        case .noResults(let provider):
            return "\(provider) returned no results. Try a shorter or rephrased query, or switch search providers in Settings."
        }
    }
}

// MARK: - DuckDuckGo HTML parsing

enum DuckDuckGoParser {
    private static let titlePattern = "<a\\b([^>]*\\bclass=[\"'][^\"']*result__a[^\"']*[\"'][^>]*)>(.*?)</a>"
    private static let snippetPattern = "<(?:a|div|span)\\b[^>]*\\bclass=[\"'][^\"']*result__snippet[^\"']*[\"'][^>]*>(.*?)</(?:a|div|span)>"

    private static let liteTitlePattern = "<a\\b([^>]*\\bclass=['\"][^'\"]*result-link[^'\"]*['\"][^>]*)>(.*?)</a>"
    private static let liteSnippetPattern = "<td\\b[^>]*\\bclass=['\"][^'\"]*result-snippet[^'\"]*['\"][^>]*>(.*?)</td>"

    static func parse(html: String, maxResults: Int) -> [SearchResult] {
        parse(html: html, maxResults: maxResults, titlePattern: titlePattern, snippetPattern: snippetPattern)
    }

    static func parseLite(html: String, maxResults: Int) -> [SearchResult] {
        parse(html: html, maxResults: maxResults, titlePattern: liteTitlePattern, snippetPattern: liteSnippetPattern)
    }

    private static func parse(html: String, maxResults: Int, titlePattern: String, snippetPattern: String) -> [SearchResult] {
        let titleMatches = html.regexMatches(titlePattern)
        guard !titleMatches.isEmpty else { return [] }
        let snippetMatches = html.regexMatches(snippetPattern)
        let ns = html as NSString
        var results: [SearchResult] = []
        var seen = Set<String>()
        var snippetCursor = 0

        for (matchIndex, match) in titleMatches.enumerated() {
            guard results.count < maxResults else { break }
            guard match.numberOfRanges >= 3 else { continue }
            let titleHTML = ns.substring(with: match.range(at: 2))
            let title = cleanInline(titleHTML)
            guard !title.isEmpty else { continue }

            // Find the first snippet that appears after this title.
            var snippet = ""
            while snippetCursor < snippetMatches.count && snippetMatches[snippetCursor].range.location < match.range.upperBound {
                snippetCursor += 1
            }
            if snippetCursor < snippetMatches.count, snippetMatches[snippetCursor].numberOfRanges >= 2 {
                let nextTitleLocation = matchIndex + 1 < titleMatches.count ? titleMatches[matchIndex + 1].range.location : Int.max
                if snippetMatches[snippetCursor].range.location < nextTitleLocation {
                    let snippetHTML = ns.substring(with: snippetMatches[snippetCursor].range(at: 1))
                    snippet = cleanInline(snippetHTML)
                }
            }

            let attributes = ns.substring(with: match.range(at: 1))
            guard let href = attributes.firstRegexGroup("href\\s*=\\s*[\"']([^\"']+)[\"']"),
                  let url = normalizedResultURL(href) else { continue }
            guard !seen.contains(url) else { continue }
            seen.insert(url)
            results.append(SearchResult(title: title, url: url, snippet: snippet.truncated(to: 320)))
        }
        return results
    }

    static func normalizedResultURL(_ href: String) -> String? {
        var candidate = HTMLText.decodeEntities(href).trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.hasPrefix("//") {
            candidate = "https:" + candidate
        } else if candidate.hasPrefix("/l/") {
            candidate = "https://duckduckgo.com" + candidate
        }
        if let components = URLComponents(string: candidate),
           let target = components.queryItems?.first(where: { $0.name == "uddg" })?.value,
           !target.isEmpty {
            candidate = target
        }
        guard let url = URLSafety.normalizedPublicURL(from: candidate) else { return nil }
        // DuckDuckGo wraps sponsored results in a click-tracking endpoint.
        if let host = url.host?.lowercased(), host.hasSuffix("duckduckgo.com"), url.path.hasPrefix("/y.js") {
            return nil
        }
        return url.absoluteString
    }

    private static func cleanInline(_ html: String) -> String {
        let withoutTags = html.removingRegex("<[^>]+>")
        let decoded = HTMLText.decodeEntities(withoutTags)
        return HTMLText.normalizeWhitespace(decoded)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Web search service

struct WebSearchService {
    let provider: SearchProvider
    let braveAPIKey: String
    let tavilyAPIKey: String

    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"

    func search(query: String, maxResults: Int = 5) async throws -> [SearchResult] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { throw WebSearchError.emptyQuery }
        let limit = min(max(maxResults, 1), 10)
        switch provider {
        case .duckDuckGo:
            return try await searchDuckDuckGo(query: trimmedQuery, limit: limit)
        case .brave:
            return try await searchBrave(query: trimmedQuery, limit: limit)
        case .tavily:
            return try await searchTavily(query: trimmedQuery, limit: limit)
        }
    }

    // MARK: DuckDuckGo (keyless)

    private func searchDuckDuckGo(query: String, limit: Int) async throws -> [SearchResult] {
        if let results = try? await fetchDuckDuckGoHTML(query: query, limit: limit), !results.isEmpty {
            return results
        }
        if let results = try? await fetchDuckDuckGoLite(query: query, limit: limit), !results.isEmpty {
            return results
        }
        throw WebSearchError.noResults("DuckDuckGo")
    }

    private func fetchDuckDuckGoHTML(query: String, limit: Int) async throws -> [SearchResult] {
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "kl", value: "wt-wt")
        ]
        guard let url = components?.url else { throw WebSearchError.requestFailed("Could not build the search URL.") }
        let html = try await Self.fetchHTML(url: url)
        return DuckDuckGoParser.parse(html: html, maxResults: limit)
    }

    private func fetchDuckDuckGoLite(query: String, limit: Int) async throws -> [SearchResult] {
        var components = URLComponents(string: "https://lite.duckduckgo.com/lite/")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "kl", value: "wt-wt")
        ]
        guard let url = components?.url else { throw WebSearchError.requestFailed("Could not build the search URL.") }
        let html = try await Self.fetchHTML(url: url)
        return DuckDuckGoParser.parseLite(html: html, maxResults: limit)
    }

    private static func fetchHTML(url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(Self.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw WebSearchError.requestFailed("DuckDuckGo returned HTTP \(http.statusCode).")
        }
        return PageFetcher.decodeText(data)
    }

    // MARK: Brave Search API

    private struct BraveResponse: Decodable {
        struct Web: Decodable {
            let results: [Item]?
        }
        struct Item: Decodable {
            let title: String?
            let url: String?
            let description: String?
        }
        let web: Web?
    }

    private func searchBrave(query: String, limit: Int) async throws -> [SearchResult] {
        let key = braveAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw WebSearchError.missingKey("Brave Search") }
        var components = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "count", value: "\(limit)")
        ]
        guard let url = components?.url else { throw WebSearchError.requestFailed("Could not build the Brave Search URL.") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw WebSearchError.requestFailed("Brave Search did not return an HTTP response.") }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw WebSearchError.requestFailed("Brave Search rejected the API key (HTTP \(http.statusCode)). Check it in Settings → Agent.")
            }
            if http.statusCode == 429 {
                throw WebSearchError.requestFailed("Brave Search rate limit reached (HTTP 429). Wait a moment and try again.")
            }
            throw WebSearchError.requestFailed("Brave Search failed with HTTP \(http.statusCode).")
        }
        guard let decoded = try? JSONDecoder().decode(BraveResponse.self, from: data) else {
            throw WebSearchError.requestFailed("Brave Search returned an unexpected response.")
        }
        var results: [SearchResult] = []
        var seen = Set<String>()
        for item in decoded.web?.results ?? [] {
            guard results.count < limit else { break }
            guard let rawURL = item.url, let normalized = URLSafety.normalizedPublicURL(from: rawURL)?.absoluteString else { continue }
            guard !seen.contains(normalized) else { continue }
            seen.insert(normalized)
            let title = HTMLText.stripTags(item.title ?? "").replacingOccurrences(of: "\n", with: " ").trimmed
            let snippet = HTMLText.stripTags(item.description ?? "").replacingOccurrences(of: "\n", with: " ").trimmed
            results.append(SearchResult(title: title.isEmpty ? normalized : title, url: normalized, snippet: snippet.truncated(to: 320)))
        }
        guard !results.isEmpty else { throw WebSearchError.noResults("Brave Search") }
        return results
    }

    // MARK: Tavily API

    private struct TavilyResponse: Decodable {
        struct Item: Decodable {
            let title: String?
            let url: String?
            let content: String?
        }
        let results: [Item]?
    }

    private func searchTavily(query: String, limit: Int) async throws -> [SearchResult] {
        let key = tavilyAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw WebSearchError.missingKey("Tavily") }
        guard let url = URL(string: "https://api.tavily.com/search") else { throw WebSearchError.requestFailed("Invalid Tavily URL.") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        let body: [String: Any] = [
            "api_key": key,
            "query": query,
            "max_results": limit,
            "search_depth": "basic",
            "include_answer": false,
            "include_raw_content": false
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw WebSearchError.requestFailed("Tavily did not return an HTTP response.") }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw WebSearchError.requestFailed("Tavily rejected the API key (HTTP \(http.statusCode)). Check it in Settings → Agent.")
            }
            if http.statusCode == 429 {
                throw WebSearchError.requestFailed("Tavily rate limit reached (HTTP 429). Wait a moment and try again.")
            }
            throw WebSearchError.requestFailed("Tavily failed with HTTP \(http.statusCode).")
        }
        guard let decoded = try? JSONDecoder().decode(TavilyResponse.self, from: data) else {
            throw WebSearchError.requestFailed("Tavily returned an unexpected response.")
        }
        var results: [SearchResult] = []
        var seen = Set<String>()
        for item in decoded.results ?? [] {
            guard results.count < limit else { break }
            guard let rawURL = item.url, let normalized = URLSafety.normalizedPublicURL(from: rawURL)?.absoluteString else { continue }
            guard !seen.contains(normalized) else { continue }
            seen.insert(normalized)
            let title = HTMLText.stripTags(item.title ?? "").replacingOccurrences(of: "\n", with: " ").trimmed
            let snippet = HTMLText.stripTags(item.content ?? "").replacingOccurrences(of: "\n", with: " ").trimmed
            results.append(SearchResult(title: title.isEmpty ? normalized : title, url: normalized, snippet: snippet.truncated(to: 320)))
        }
        guard !results.isEmpty else { throw WebSearchError.noResults("Tavily") }
        return results
    }
}

// MARK: - URL safety

enum URLSafety {
    /// Accepts only http(s) URLs that point at public internet hosts. This keeps a
    /// prompt-injected model from probing localhost, the user's router or LAN.
    static func normalizedPublicURL(from input: String) -> URL? {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        guard raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        if !raw.contains("://") {
            raw = "https://" + raw
        }
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else { return nil }
        guard url.user == nil, url.password == nil else { return nil }
        if isBlockedHost(host) { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = nil
        return components.url ?? url
    }

    static func isBlockedHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if host == "localhost" || host == "0.0.0.0" || host == "::1" || host == "::" { return true }
        if host.hasSuffix(".local") || host.hasSuffix(".localhost") || host.hasSuffix(".internal") || host.hasSuffix(".home.arpa") { return true }
        if host.hasPrefix("127.") || host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("169.254.") { return true }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) { return true }
        }
        if host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80:") {
            // Unique-local and link-local IPv6 literals.
            if host.contains(":") { return true }
        }
        return false
    }
}

// MARK: - Page fetching

struct FetchedPage: Equatable, Sendable {
    let title: String
    let url: URL
    let text: String
    let contentType: String
    let truncated: Bool
    let publishedDate: String?

    init(
        title: String,
        url: URL,
        text: String,
        contentType: String,
        truncated: Bool,
        publishedDate: String? = nil
    ) {
        self.title = title
        self.url = url
        self.text = text
        self.contentType = contentType
        self.truncated = truncated
        self.publishedDate = publishedDate
    }
}

enum PageFetchFormat: String, Equatable, Sendable {
    case markdown
    case text
    case html
}

enum PageFetchError: LocalizedError {
    case invalidURL
    case blockedURL
    case unsafeRedirect
    case tooManyRedirects
    case emptyResponse
    case tooLarge
    case timeout
    case httpStatus(Int)
    case unsupportedContentType(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "That is not a valid http(s) URL."
        case .blockedURL:
            return "LocalAgent only fetches public web pages. Localhost, private-network and link-local addresses are blocked."
        case .unsafeRedirect:
            return "The page redirected to a blocked or non-web address."
        case .tooManyRedirects:
            return "Too many redirects."
        case .emptyResponse:
            return "The page returned an empty response."
        case .tooLarge:
            return "The page is too large to read (over 5 MB)."
        case .timeout:
            return "Request timed out."
        case .httpStatus(let code):
            return "The page returned HTTP \(code)."
        case .unsupportedContentType(let type):
            return "This content type is not readable as text (\(type)). LocalAgent can read web pages, plain text and JSON."
        }
    }
}

final class SafeRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maxRedirects: Int
    private var rejected = false
    private var redirects = 0
    private var exceeded = false

    init(maxRedirects: Int = 10) {
        self.maxRedirects = maxRedirects
    }

    var didRejectRedirect: Bool {
        lock.lock()
        defer { lock.unlock() }
        return rejected
    }

    var didExceedMaxRedirects: Bool {
        lock.lock()
        defer { lock.unlock() }
        return exceeded
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        redirects += 1
        if redirects > maxRedirects {
            exceeded = true
            lock.unlock()
            completionHandler(nil)
            return
        }
        lock.unlock()
        let target = request.url?.absoluteString ?? ""
        if URLSafety.normalizedPublicURL(from: target) == nil {
            lock.lock()
            rejected = true
            lock.unlock()
            completionHandler(nil)
        } else {
            completionHandler(request)
        }
    }
}

enum PageFetcher {
    static let maximumBytes = 5_000_000

    static func fetch(
        urlString: String,
        maxChars: Int = 8000,
        format: PageFetchFormat = .text,
        timeoutSeconds: TimeInterval = 30
    ) async throws -> FetchedPage {
        guard let url = URLSafety.normalizedPublicURL(from: urlString) else {
            if urlString.contains("://") {
                throw PageFetchError.blockedURL
            }
            throw PageFetchError.invalidURL
        }
        let limit = min(max(maxChars, 1000), 20_000)
        var request = URLRequest(url: url)
        request.timeoutInterval = min(max(timeoutSeconds, 1), 120)
        request.setValue(WebSearchService.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(acceptHeader(for: format), forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        let redirectDelegate = SafeRedirectDelegate()
        do {
            let (data, response) = try await URLSession.shared.data(for: request, delegate: redirectDelegate)
            guard !redirectDelegate.didExceedMaxRedirects else {
                throw PageFetchError.tooManyRedirects
            }
            guard !redirectDelegate.didRejectRedirect else {
                throw PageFetchError.unsafeRedirect
            }
            guard let http = response as? HTTPURLResponse else {
                throw PageFetchError.emptyResponse
            }
            guard let finalString = http.url?.absoluteString,
                  let finalURL = URLSafety.normalizedPublicURL(from: finalString) else {
                throw PageFetchError.unsafeRedirect
            }
            return try process(data: data, http: http, finalURL: finalURL, rawText: decodeText(data), limit: limit, format: format)
        } catch let error as PageFetchError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if redirectDelegate.didExceedMaxRedirects {
                throw PageFetchError.tooManyRedirects
            }
            if redirectDelegate.didRejectRedirect {
                throw PageFetchError.unsafeRedirect
            }
            if let urlError = error as? URLError, urlError.code == .timedOut {
                throw PageFetchError.timeout
            }
            throw error
        }
    }

    private static func acceptHeader(for format: PageFetchFormat) -> String {
        switch format {
        case .markdown:
            return "text/markdown;q=1.0, text/x-markdown;q=0.9, text/plain;q=0.8, text/html;q=0.7, */*;q=0.1"
        case .text:
            return "text/plain;q=1.0, text/markdown;q=0.9, text/html;q=0.8, */*;q=0.1"
        case .html:
            return "text/html;q=1.0, application/xhtml+xml;q=0.9, text/plain;q=0.8, text/markdown;q=0.7, */*;q=0.1"
        }
    }

    private static func process(data: Data, http: HTTPURLResponse, finalURL: URL, rawText: String, limit: Int, format: PageFetchFormat) throws -> FetchedPage {
        guard (200...299).contains(http.statusCode) else {
            throw PageFetchError.httpStatus(http.statusCode)
        }
        guard !data.isEmpty else { throw PageFetchError.emptyResponse }
        guard data.count <= maximumBytes else { throw PageFetchError.tooLarge }

        let contentTypeHeader = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        let headerType = String(contentTypeHeader.split(separator: ";").first ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let mime = (http.mimeType ?? headerType).lowercased()
        let looksLikeHTML = mime.contains("html") || rawText.prefix(600).lowercased().contains("<html") || rawText.prefix(600).lowercased().contains("<!doctype html")

        if looksLikeHTML || mime.isEmpty {
            let fallbackTitle = finalURL.host ?? "Web page"
            let extractedTitle = HTMLText.extractTitle(from: rawText)?.trimmed ?? ""
            let title = extractedTitle.isEmpty ? fallbackTitle : extractedTitle
            let publishedDate = HTMLText.extractPublishedDate(from: rawText)
            switch format {
            case .html:
                let text = HTMLText.truncateForAgent(rawText, maxLength: limit)
                return FetchedPage(
                    title: title,
                    url: finalURL,
                    text: text,
                    contentType: "text/html",
                    truncated: rawText.count > limit,
                    publishedDate: publishedDate
                )
            case .markdown:
                let extracted = HTMLText.extractMarkdown(from: rawText, maxLength: limit)
                return FetchedPage(
                    title: title,
                    url: finalURL,
                    text: extracted.text,
                    contentType: "text/html",
                    truncated: extracted.text.contains("[Content truncated at"),
                    publishedDate: publishedDate
                )
            case .text:
                let extracted = HTMLText.extractReadableText(from: rawText, maxLength: limit)
                return FetchedPage(
                    title: title,
                    url: finalURL,
                    text: extracted.text,
                    contentType: "text/html",
                    truncated: extracted.text.contains("[Content truncated at"),
                    publishedDate: publishedDate
                )
            }
        }

        if mime.contains("json") || mime.contains("+json") {
            var pretty = rawText
            if let object = try? JSONSerialization.jsonObject(with: data),
               let formatted = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
               let string = String(data: formatted, encoding: .utf8) {
                pretty = string
            }
            let text = HTMLText.truncateForAgent(pretty, maxLength: limit)
            let title = "JSON document from \(finalURL.host ?? "web")"
            return FetchedPage(
                title: title,
                url: finalURL,
                text: text,
                contentType: "application/json",
                truncated: pretty.count > limit
            )
        }

        if mime.hasPrefix("text/") || mime.contains("xml") || mime.contains("markdown") || mime.isEmpty {
            let normalized = rawText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            let text = HTMLText.truncateForAgent(normalized, maxLength: limit)
            let title = finalURL.host ?? "Text document"
            return FetchedPage(
                title: title,
                url: finalURL,
                text: text,
                contentType: mime.isEmpty ? "text/plain" : mime,
                truncated: normalized.count > limit
            )
        }

        throw PageFetchError.unsupportedContentType(mime.isEmpty ? "unknown" : mime)
    }

    static func decodeText(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let latin1 = String(data: data, encoding: .isoLatin1) { return latin1 }
        if let windows = String(data: data, encoding: .windowsCP1252) { return windows }
        return String(decoding: data, as: UTF8.self)
    }
}
