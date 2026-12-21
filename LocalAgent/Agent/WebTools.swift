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
    case blockedURL
    case unresolvedHost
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
        case .unresolvedHost:
            return "Could not resolve that website's address."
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

final class SafeRedirectDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maxRedirects: Int
    private let maximumBytes: Int
    private let resolveHost: @Sendable (String) async -> [String]
    private var rejected = false
    private var exceeded = false
    private var tooLarge = false
    private var redirects = 0
    private var buffer = Data()
    private var httpResponse: HTTPURLResponse?
    private var completion: ((Result<(Data, HTTPURLResponse), Error>) -> Void)?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var finished = false

    init(
        maxRedirects: Int = 10,
        maximumBytes: Int = PageFetcher.maximumBytes,
        resolveHost: @escaping @Sendable (String) async -> [String] = { host in
            await NetworkHostResolver.addresses(for: host)
        }
    ) {
        self.maxRedirects = maxRedirects
        self.maximumBytes = maximumBytes
        self.resolveHost = resolveHost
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

    func perform(
        request: URLRequest,
        configuration: URLSessionConfiguration
    ) async throws -> (Data, HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                lock.lock()
                completion = { result in continuation.resume(with: result) }
                let newSession = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                session = newSession
                let newTask = newSession.dataTask(with: request)
                task = newTask
                lock.unlock()
                newTask.resume()
            }
        } onCancel: {
            self.cancelCurrentTask()
        }
    }

    private func cancelCurrentTask() {
        lock.lock()
        let currentTask = task
        lock.unlock()
        currentTask?.cancel()
    }

    private func markRejected() {
        lock.lock()
        rejected = true
        lock.unlock()
    }

    private func finish(_ result: Result<(Data, HTTPURLResponse), Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let callback = completion
        let activeSession = session
        completion = nil
        session = nil
        task = nil
        lock.unlock()
        activeSession?.finishTasksAndInvalidate()
        callback?(result)
    }

    private func fail(_ error: Error) {
        lock.lock()
        let currentTask = task
        lock.unlock()
        currentTask?.cancel()
        finish(.failure(error))
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            fail(PageFetchError.emptyResponse)
            return
        }
        guard (200...299).contains(http.statusCode) else {
            completionHandler(.cancel)
            fail(PageFetchError.httpStatus(http.statusCode))
            return
        }
        if http.expectedContentLength > Int64(maximumBytes) {
            completionHandler(.cancel)
            fail(PageFetchError.tooLarge)
            return
        }
        lock.lock()
        httpResponse = http
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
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
            if let urlError = error as? URLError, urlError.code == .cancelled {
                lock.lock()
                let hitLimit = tooLarge
                lock.unlock()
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
        finish(.success((data, response)))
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
        let exceededNow = redirects > maxRedirects
        if exceededNow { exceeded = true }
        lock.unlock()
        if exceededNow {
            completionHandler(nil)
            finish(.failure(PageFetchError.tooManyRedirects))
            return
        }
        guard let target = request.url,
              let normalized = URLSafety.normalizedPublicURL(from: target.absoluteString) else {
            markRejected()
            completionHandler(nil)
            finish(.failure(PageFetchError.unsafeRedirect))
            return
        }
        var safeRequest = request
        safeRequest.url = normalized
        let host = normalized.host ?? ""
        if URLSafety.isIPLiteral(host) {
            completionHandler(safeRequest)
            return
        }
        let resolver = resolveHost
        Task { [weak self] in
            let addresses = await resolver(host)
            let allowed = !addresses.isEmpty && !addresses.contains(where: { URLSafety.isBlockedHost($0) })
            if allowed {
                completionHandler(safeRequest)
                return
            }
            self?.markRejected()
            completionHandler(nil)
            self?.finish(.failure(PageFetchError.unsafeRedirect))
        }
    }
}

enum PageFetcher {
    static let maximumBytes = 5_000_000

    static func fetch(
        urlString: String,
        maxChars: Int = 8000,
        format: PageFetchFormat = .text,
        timeoutSeconds: TimeInterval = 30,
        focusQuery: String = "",
        session: URLSession = .shared,
        resolveHost: (@Sendable (String) async -> [String])? = nil
    ) async throws -> FetchedPage {
        guard let url = URLSafety.normalizedPublicURL(from: urlString) else {
            if urlString.contains("://") {
                throw PageFetchError.blockedURL
            }
            throw PageFetchError.invalidURL
        }
        let resolver: @Sendable (String) async -> [String] = resolveHost ?? { host in
            await NetworkHostResolver.addresses(for: host)
        }
        if let host = url.host, !URLSafety.isIPLiteral(host) {
            let addresses = await resolver(host)
            if Task.isCancelled {
                throw CancellationError()
            }
            if addresses.isEmpty {
                throw PageFetchError.unresolvedHost
            }
            if addresses.contains(where: { URLSafety.isBlockedHost($0) }) {
                throw PageFetchError.blockedURL
            }
        }
        let limit = min(max(maxChars, 1000), 20_000)
        var request = URLRequest(url: url)
        request.timeoutInterval = min(max(timeoutSeconds, 1), 120)
        request.setValue(WebSearchService.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(acceptHeader(for: format), forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        let delegate = SafeRedirectDelegate(resolveHost: resolver)
        do {
            let (data, http) = try await delegate.perform(
                request: request,
                configuration: session.configuration
            )
            guard let finalString = http.url?.absoluteString,
                  let finalURL = URLSafety.normalizedPublicURL(from: finalString) else {
                throw PageFetchError.unsafeRedirect
            }
            let effectiveFocus = effectiveFocusQuery(base: focusQuery, url: finalURL)
            return try process(
                data: data,
                http: http,
                finalURL: finalURL,
                rawText: decodeText(data),
                limit: limit,
                format: format,
                focusQuery: effectiveFocus
            )
        } catch let error as PageFetchError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if delegate.didExceedMaxRedirects {
                throw PageFetchError.tooManyRedirects
            }
            if delegate.didRejectRedirect {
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

    private static func effectiveFocusQuery(base: String, url: URL) -> String {
        var parts: [String] = []
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { parts.append(trimmed) }
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
            for item in items where ["modellist", "models", "model"].contains(item.name.lowercased()) {
                if let value = item.value, !value.isEmpty {
                    parts.append(
                        value
                            .replacingOccurrences(of: ",", with: " ")
                            .replacingOccurrences(of: "-", with: " ")
                    )
                }
            }
        }
        return parts.joined(separator: " ")
    }

    private static func process(
        data: Data,
        http: HTTPURLResponse,
        finalURL: URL,
        rawText: String,
        limit: Int,
        format: PageFetchFormat,
        focusQuery: String
    ) throws -> FetchedPage {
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
                let extracted = HTMLText.extractMarkdown(
                    from: rawText,
                    maxLength: limit,
                    focusQuery: focusQuery
                )
                return FetchedPage(
                    title: title,
                    url: finalURL,
                    text: extracted.text,
                    contentType: "text/html",
                    truncated: extracted.text.contains("[Content truncated at")
                        || extracted.text.contains("[Content trimmed to"),
                    publishedDate: publishedDate
                )
            case .text:
                let extracted = HTMLText.extractReadableText(
                    from: rawText,
                    maxLength: limit,
                    focusQuery: focusQuery
                )
                return FetchedPage(
                    title: title,
                    url: finalURL,
                    text: extracted.text,
                    contentType: "text/html",
                    truncated: extracted.text.contains("[Content truncated at")
                        || extracted.text.contains("[Content trimmed to"),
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
