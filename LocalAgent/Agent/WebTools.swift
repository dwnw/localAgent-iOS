import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// MARK: - Search results

struct SearchResult: Codable, Hashable, Sendable {
    let title: String
    let url: String
    let snippet: String
    let published: String?

    init(title: String, url: String, snippet: String, published: String? = nil) {
        self.title = title
        self.url = url
        self.snippet = snippet
        self.published = published
    }

    var sourceReference: SourceReference? {
        guard let parsed = URLSafety.normalizedPublicURL(from: url) else { return nil }
        return SourceReference(title: title, url: parsed, snippet: snippet.isEmpty ? nil : snippet)
    }
}

enum WebSearchError: LocalizedError {
    case emptyQuery
    case missingKey(String)
    case httpStatus(provider: String, status: Int)
    case requestFailed(String)
    case noResults(String)

    var errorDescription: String? {
        switch self {
        case .emptyQuery:
            return "The search query was empty."
        case .missingKey(let provider):
            return "\(provider) needs an API key. Add one in Settings → Agent, or switch to DuckDuckGo."
        case .httpStatus(_, let status):
            return "Web search request failed (HTTP \(status))"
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
            results.append(SearchResult(title: title, url: url, snippet: snippet))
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
        var lastError: Error?
        do {
            let results = try await fetchDuckDuckGoHTML(query: query, limit: limit)
            if !results.isEmpty { return results }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
            throw CancellationError()
        } catch {
            lastError = error
        }
        do {
            let results = try await fetchDuckDuckGoLite(query: query, limit: limit)
            if !results.isEmpty { return results }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
            throw CancellationError()
        } catch {
            if lastError == nil { lastError = error }
        }
        if let lastError { throw lastError }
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
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue(Self.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw WebSearchError.httpStatus(provider: "DuckDuckGo", status: http.statusCode)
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
            let page_age: String?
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
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw WebSearchError.requestFailed("Brave Search did not return an HTTP response.") }
        guard (200...299).contains(http.statusCode) else {
            throw WebSearchError.httpStatus(provider: "Brave Search", status: http.statusCode)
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
            results.append(SearchResult(
                title: title.isEmpty ? normalized : title,
                url: normalized,
                snippet: snippet,
                published: item.page_age
            ))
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
            let published_date: String?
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
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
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
            throw WebSearchError.httpStatus(provider: "Tavily", status: http.statusCode)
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
            results.append(SearchResult(
                title: title.isEmpty ? normalized : title,
                url: normalized,
                snippet: snippet,
                published: item.published_date
            ))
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

    private static func normalizedHost(_ rawHost: String) -> String {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    static func isIPLiteral(_ rawHost: String) -> Bool {
        let host = normalizedHost(rawHost)
        var address4 = in_addr()
        var address6 = in6_addr()
        if inet_pton(AF_INET, host, &address4) == 1 { return true }
        if inet_pton(AF_INET6, host, &address6) == 1 { return true }
        return parseLooseIPv4(host) != nil
    }

    static func isBlockedHost(_ rawHost: String) -> Bool {
        let host = normalizedHost(rawHost)
        guard !host.isEmpty else { return true }
        if host == "localhost" || host == "0.0.0.0" || host == "::1" || host == "::" { return true }
        if host.hasSuffix(".local") || host.hasSuffix(".localhost") || host.hasSuffix(".internal") || host.hasSuffix(".home.arpa") { return true }

        if host.contains(":") {
            if host.contains("%") { return true }
            var address = in6_addr()
            guard inet_pton(AF_INET6, host, &address) == 1 else { return true }
            let bytes = withUnsafeBytes(of: &address) { Array($0) }
            if isBlockedIPv6(bytes) { return true }
            if let embedded = embeddedIPv4(from: bytes) {
                return isBlockedIPv4(embedded)
            }
            return false
        }

        if let bytes = parseLooseIPv4(host) {
            return isBlockedIPv4(bytes)
        }
        // Numeric-looking dotted hosts are parsed as IPv4 by URLSession. If a
        // host only has digits/hex/octal pieces but failed parsing, block it
        // instead of trusting an ambiguous interpretation.
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if let last = labels.last, !last.isEmpty, last.allSatisfy({ $0.isNumber || $0 == "x" || $0 == "X" }),
           labels.allSatisfy({ label in
               label.allSatisfy { $0.isNumber || $0 == "x" || $0 == "X" || $0 == "a" || $0 == "b" || $0 == "c" || $0 == "d" || $0 == "e" || $0 == "f" }
           }) {
            return true
        }
        return false
    }

    private static func parseLooseIPv4(_ host: String) -> [UInt8]? {
        guard !host.isEmpty, !host.contains(":") else { return nil }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard (1...4).contains(parts.count) else { return nil }
        var numbers: [UInt64] = []
        for part in parts {
            guard !part.isEmpty, let number = parseIPv4Component(part) else { return nil }
            numbers.append(number)
        }
        switch numbers.count {
        case 1:
            guard numbers[0] <= 0xFFFF_FFFF else { return nil }
            return ipv4Bytes(numbers[0])
        case 2:
            guard numbers[0] <= 0xFF, numbers[1] <= 0x00FF_FFFF else { return nil }
            return ipv4Bytes((numbers[0] << 24) | numbers[1])
        case 3:
            guard numbers[0] <= 0xFF, numbers[1] <= 0xFF, numbers[2] <= 0xFFFF else { return nil }
            return ipv4Bytes((numbers[0] << 24) | (numbers[1] << 16) | numbers[2])
        case 4:
            guard numbers.allSatisfy({ $0 <= 0xFF }) else { return nil }
            return numbers.map { UInt8($0) }
        default:
            return nil
        }
    }

    private static func parseIPv4Component(_ part: String) -> UInt64? {
        let lower = part.lowercased()
        if lower.hasPrefix("0x") {
            let digits = String(lower.dropFirst(2))
            guard !digits.isEmpty else { return nil }
            return UInt64(digits, radix: 16)
        }
        if lower.count > 1, lower.hasPrefix("0") {
            return UInt64(String(lower.dropFirst()), radix: 8)
        }
        return UInt64(lower, radix: 10)
    }

    private static func ipv4Bytes(_ value: UInt64) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
    }

    private static func isBlockedIPv4(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 4 else { return true }
        let first = bytes[0]
        let second = bytes[1]
        if first == 0 || first == 10 || first == 127 { return true }
        if first == 100, (64...127).contains(Int(second)) { return true }
        if first == 169, second == 254 { return true }
        if first == 172, (16...31).contains(Int(second)) { return true }
        if first == 192, second == 168 { return true }
        if first == 192, second == 0, bytes[2] == 0 || bytes[2] == 2 { return true }
        if first == 198, second == 18 || second == 19 { return true }
        if first == 198, second == 51, bytes[2] == 100 { return true }
        if first == 203, second == 0, bytes[2] == 113 { return true }
        if first >= 224 { return true }
        return false
    }

    private static func isBlockedIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        if bytes.allSatisfy({ $0 == 0 }) { return true }
        if bytes[0..<15].allSatisfy({ $0 == 0 }), bytes[15] == 1 { return true }
        if (bytes[0] & 0xFE) == 0xFC { return true }
        if bytes[0] == 0xFE, (bytes[1] & 0xC0) == 0x80 { return true }
        if bytes[0] == 0xFF { return true }
        return false
    }

    private static func embeddedIPv4(from bytes: [UInt8]) -> [UInt8]? {
        guard bytes.count == 16 else { return nil }
        // IPv4-mapped ::ffff:a.b.c.d
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return Array(bytes[12..<16])
        }
        // IPv4-compatible ::a.b.c.d (deprecated, but still interpreted by some stacks)
        if bytes[0..<12].allSatisfy({ $0 == 0 }) {
            return Array(bytes[12..<16])
        }
        return nil
    }
}

enum NetworkHostResolver {
    static func addresses(for host: String) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            resolveAddresses(host: host)
        }.value
    }

    private static func resolveAddresses(host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_STREAM
        #else
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #endif
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
            return []
        }
        defer { freeaddrinfo(first) }
        var addresses: [String] = []
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let info = current {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                info.pointee.ai_addr,
                info.pointee.ai_addrlen,
                &buffer,
                socklen_t(buffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            if status == 0 {
                let address = String(cString: buffer)
                if !addresses.contains(address) {
                    addresses.append(address)
                }
            }
            current = info.pointee.ai_next
        }
        return addresses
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
    case credentials
    case blockedURL
    case unresolvedHost
    case tooManyRedirects
    case emptyResponse
    case tooLarge
    case timeout
    case requestFailed(String)
    case unsupportedImage(String)
    case unsupportedContentType(String)
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "URL must use http:// or https://"
        case .credentials:
            return "URL must not include credentials"
        case .blockedURL:
            return "LocalAgent only fetches public web pages. Localhost, private-network and link-local addresses are blocked."
        case .unresolvedHost:
            return "Could not resolve that website's address."
        case .tooManyRedirects:
            return "Too many redirects (more than \(PageFetcher.maxRedirects))"
        case .emptyResponse:
            return "The page returned an empty response."
        case .tooLarge:
            return "Response too large (exceeds \(PageFetcher.maximumBytes) byte limit)"
        case .timeout:
            return "Request timed out"
        case .requestFailed(let message):
            return message
        case .unsupportedImage(let mime):
            return "Unsupported fetched image content type: \(mime)"
        case .unsupportedContentType(let mime):
            return "Unsupported fetched file content type: \(mime)"
        case .httpStatus(let code):
            return "StatusCode: non 2xx status code (\(code))"
        }
    }
}

private enum OpenCodeFetchError: Error {
    case cloudflareChallenge
}

struct FetchHTTPResult: @unchecked Sendable {
    let data: Data
    let response: HTTPURLResponse
}

/// Streams a response into memory up to the opencode 5 MiB response limit
/// without following redirects; opencode follows and validates them itself.
final class SafeRedirectDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maximumBytes: Int
    private let responseValidator: ((HTTPURLResponse) -> Error?)?
    private var buffer = Data()
    private var httpResponse: HTTPURLResponse?
    private var completion: ((Result<FetchHTTPResult, Error>) -> Void)?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var timeoutTask: Task<Void, Never>?
    private var finished = false
    private var tooLarge = false
    private var pendingError: Error?
    private var ignoreBody = false

    init(
        maximumBytes: Int = PageFetcher.maximumBytes,
        responseValidator: ((HTTPURLResponse) -> Error?)? = nil
    ) {
        self.maximumBytes = maximumBytes
        self.responseValidator = responseValidator
    }

    func perform(
        request: URLRequest,
        configuration: URLSessionConfiguration,
        timeout: TimeInterval
    ) async throws -> FetchHTTPResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if finished || Task.isCancelled {
                    finished = true
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                completion = { result in
                    switch result {
                    case .success(let value):
                        continuation.resume(returning: value)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
                let newSession = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                session = newSession
                let newTask = newSession.dataTask(with: request)
                task = newTask
                let nanoseconds = UInt64(min(max(timeout, 0) * 1_000_000_000, Double(UInt64.max)))
                timeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(nanoseconds: nanoseconds)
                    } catch {
                        return
                    }
                    self?.timeoutCurrentRequest()
                }
                lock.unlock()
                newTask.resume()
            }
        } onCancel: {
            self.cancelCurrentRequest()
        }
    }

    private func timeoutCurrentRequest() {
        fail(PageFetchError.timeout)
    }

    private func cancelCurrentRequest() {
        fail(CancellationError())
    }

    private func finish(_ result: Result<FetchHTTPResult, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let callback = completion
        let activeSession = session
        let activeTimeout = timeoutTask
        completion = nil
        session = nil
        task = nil
        timeoutTask = nil
        lock.unlock()
        activeTimeout?.cancel()
        activeSession?.finishTasksAndInvalidate()
        callback?(result)
    }

    private func fail(_ error: Error) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        let currentTask = task
        lock.unlock()
        finish(.failure(error))
        currentTask?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            failBeforeResponse(PageFetchError.emptyResponse, completionHandler: completionHandler)
            return
        }
        lock.lock()
        httpResponse = http
        ignoreBody = !(200...299).contains(http.statusCode)
        lock.unlock()
        if (200...299).contains(http.statusCode) {
            if let error = responseValidator?(http) {
                failBeforeResponse(error, completionHandler: completionHandler)
                return
            }
            if http.expectedContentLength > Int64(maximumBytes) {
                failBeforeResponse(PageFetchError.tooLarge, completionHandler: completionHandler)
                return
            }
        }
        completionHandler(.allow)
    }

    private func failBeforeResponse(
        _ error: Error,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        pendingError = error
        lock.unlock()
        completionHandler(.cancel)
        fail(error)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if ignoreBody {
            lock.unlock()
            return
        }
        if buffer.count + data.count > maximumBytes {
            tooLarge = true
            lock.unlock()
            fail(PageFetchError.tooLarge)
            return
        }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            lock.lock()
            let early = pendingError
            let hitLimit = tooLarge
            lock.unlock()
            if let early {
                finish(.failure(early))
            } else if let urlError = error as? URLError, urlError.code == .cancelled {
                finish(.failure(hitLimit ? PageFetchError.tooLarge : CancellationError()))
            } else {
                finish(.failure(error))
            }
            return
        }
        lock.lock()
        let data = buffer
        let response = httpResponse
        lock.unlock()
        guard let response else {
            finish(.failure(PageFetchError.emptyResponse))
            return
        }
        finish(.success(FetchHTTPResult(data: data, response: response)))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum PageFetcher {
    static let maximumBytes = OpenCodeHTML.maxMarkdownBytes
    static let defaultTimeoutSeconds: TimeInterval = 30
    static let maxTimeoutSeconds: TimeInterval = 120
    static let maxRedirects = 10

    static let openCodeUserAgent =
        "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; OpenCode-User/1.0; +https://opencode.ai"

    private static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]

    static func fetch(
        urlString: String,
        format: PageFetchFormat = .markdown,
        timeoutSeconds: TimeInterval = PageFetcher.defaultTimeoutSeconds,
        session: URLSession = .shared,
        resolveHost: (@Sendable (String) async -> [String])? = nil
    ) async throws -> FetchedPage {
        let withoutFragment = urlString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? urlString
        let stripped = withoutFragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: stripped),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            throw PageFetchError.invalidURL
        }
        guard url.user == nil, url.password == nil else {
            throw PageFetchError.credentials
        }
        let resolver: @Sendable (String) async -> [String] = resolveHost ?? { host in
            await NetworkHostResolver.addresses(for: host)
        }
        guard timeoutSeconds.isFinite, timeoutSeconds > 0 else {
            throw PageFetchError.timeout
        }
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        func execute(current: URL, userAgent: String, redirects: Int) async throws -> (Data, HTTPURLResponse, URL) {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw PageFetchError.timeout }
            try await validateHost(current, resolver: resolver)
            var request = URLRequest(url: current)
            request.timeoutInterval = max(0.05, remaining)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.httpShouldHandleCookies = false
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue(acceptHeader(for: format), forHTTPHeaderField: "Accept")
            request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

            let delegate = SafeRedirectDelegate(responseValidator: { response in
                let contentType = header("content-type", response: response) ?? ""
                let mime = essence(contentType)
                if isImageAttachment(mime) {
                    return PageFetchError.unsupportedImage(mime)
                }
                if !isTextual(mime) {
                    return PageFetchError.unsupportedContentType(mime)
                }
                return nil
            })
            let fetched: FetchHTTPResult
            do {
                fetched = try await delegate.perform(
                    request: request,
                    configuration: session.configuration,
                    timeout: remaining
                )
            } catch let error as PageFetchError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .timedOut {
                throw PageFetchError.timeout
            } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
                throw CancellationError()
            } catch {
                throw PageFetchError.requestFailed(error.localizedDescription)
            }

            let data = fetched.data
            let response = fetched.response
            let status = response.statusCode
            if redirectStatuses.contains(status), let location = header("location", response: response) {
                guard redirects < maxRedirects else {
                    throw PageFetchError.tooManyRedirects
                }
                guard let target = URL(string: location, relativeTo: current)?.absoluteURL else {
                    throw PageFetchError.invalidURL
                }
                guard let targetScheme = target.scheme?.lowercased(),
                      targetScheme == "http" || targetScheme == "https" else {
                    throw PageFetchError.invalidURL
                }
                guard target.user == nil, target.password == nil else {
                    throw PageFetchError.credentials
                }
                var components = URLComponents(url: target, resolvingAgainstBaseURL: false)
                components?.fragment = nil
                let next = components?.url ?? target
                return try await execute(current: next, userAgent: userAgent, redirects: redirects + 1)
            }
            if status == 403, header("cf-mitigated", response: response) == "challenge" {
                throw OpenCodeFetchError.cloudflareChallenge
            }
            guard (200...299).contains(status) else {
                throw PageFetchError.requestFailed(
                    "StatusCode: non 2xx status code (\(status) GET \(current.absoluteString))"
                )
            }
            return (data, response, current)
        }

        let result: (Data, HTTPURLResponse, URL)
        do {
            result = try await execute(current: url, userAgent: openCodeUserAgent, redirects: 0)
        } catch OpenCodeFetchError.cloudflareChallenge {
            result = try await execute(current: url, userAgent: "opencode", redirects: 0)
        }

        let (data, response, finalURL) = result
        let contentTypeHeader = header("content-type", response: response) ?? ""
        let rawText = String(decoding: data, as: UTF8.self)
        let output: String
        if contentTypeHeader.contains("text/html") {
            switch format {
            case .markdown:
                output = OpenCodeHTML.convertHTMLToMarkdown(rawText)
            case .text:
                output = OpenCodeHTML.extractTextFromHTML(rawText)
            case .html:
                output = rawText
            }
        } else {
            output = rawText
        }
        return FetchedPage(
            title: finalURL.host ?? "Web page",
            url: finalURL,
            text: output,
            contentType: contentTypeHeader,
            truncated: false,
            publishedDate: nil
        )
    }

    private static func validateHost(
        _ url: URL,
        resolver: @Sendable (String) async -> [String]
    ) async throws {
        guard let host = url.host, !host.isEmpty else {
            throw PageFetchError.invalidURL
        }
        if URLSafety.isBlockedHost(host) {
            throw PageFetchError.blockedURL
        }
        if !URLSafety.isIPLiteral(host) {
            let addresses = await resolver(host)
            if Task.isCancelled { throw CancellationError() }
            if addresses.isEmpty { throw PageFetchError.unresolvedHost }
            if addresses.contains(where: { URLSafety.isBlockedHost($0) }) {
                throw PageFetchError.blockedURL
            }
        }
    }

    private static func header(_ name: String, response: HTTPURLResponse) -> String? {
        if let value = response.value(forHTTPHeaderField: name) {
            return value
        }
        let lower = name.lowercased()
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, key.lowercased() == lower {
                return "\(value)"
            }
        }
        return nil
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

    private static func essence(_ mime: String) -> String {
        String(mime.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func isImageAttachment(_ mime: String) -> Bool {
        mime.hasPrefix("image/") && mime != "image/svg+xml" && mime != "image/vnd.fastbidsheet"
    }

    private static func isTextual(_ mime: String) -> Bool {
        if mime.isEmpty { return true }
        return mime.hasPrefix("text/")
            || mime == "application/json"
            || mime.hasSuffix("+json")
            || mime == "application/xml"
            || mime.hasSuffix("+xml")
            || mime == "application/javascript"
            || mime == "application/x-javascript"
    }

    static func decodeText(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }
}
