import Foundation

// MARK: - Planning

/// Deterministic query planning for small on-device models. Instead of asking a
/// 2B model to decide what to search and which pages to read, Swift expands the
/// request into a small, targeted set of searches.
enum ResearchPlanner {
    struct Plan: Equatable, Sendable {
        let originalQuery: String
        let searches: [String]
        let entities: [String]
        let isComparison: Bool
        let directURL: String?
    }

    static let comparisonAspects: [String] = [
        "specs", "specifications", "review", "reviews", "camera", "battery",
        "performance", "chip", "display", "screen", "design", "price", "cost",
        "software", "updates", "pros", "cons", "rating", "benchmark", "comparison"
    ]

    static func plan(query: String, now: Date = Date()) -> Plan {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let year = String(Calendar(identifier: .gregorian).component(.year, from: now))

        if let urlString = trimmed.firstRegexGroup("(https?://[^\\s]+)"),
           let normalized = URLSafety.normalizedPublicURL(from: urlString) {
            return Plan(
                originalQuery: trimmed,
                searches: [],
                entities: [],
                isComparison: false,
                directURL: normalized.absoluteString
            )
        }

        if let pair = comparisonPair(in: trimmed) {
            let left = cleanEntity(pair.0)
            let right = cleanEntity(pair.1)
            guard !left.isEmpty, !right.isEmpty else {
                return searchPlan(query: trimmed, year: year)
            }
            let entities = [left, right]
            var searches = [
                "\(left) specs review \(year)",
                "\(right) specs review \(year)",
                "\(left) vs \(right) comparison review \(year)",
                "\(left) \(right) pros and cons review"
            ]
            searches = deduplicateSearches(searches)
            return Plan(
                originalQuery: trimmed,
                searches: searches,
                entities: entities,
                isComparison: true,
                directURL: nil
            )
        }

        return searchPlan(query: trimmed, year: year)
    }

    private static func searchPlan(query: String, year: String) -> Plan {
        let lower = query.lowercased()
        var searches = [query]
        if !lower.contains(year) {
            searches.append("\(query) \(year)")
        }
        if !lower.contains("review") && !lower.contains("facts") {
            searches.append("\(query) facts explanation")
        }
        return Plan(
            originalQuery: query,
            searches: deduplicateSearches(searches),
            entities: [],
            isComparison: false,
            directURL: nil
        )
    }

    private static func comparisonPair(in query: String) -> (String, String)? {
        let patterns = [
            "(?:what(?:'s| is| are)?(?: the)? )?differences? between (.+?) and (.+)",
            "compare (.+?) (?:with|to|and|vs\\.?|versus) (.+)",
            "which is better[,:]? (.+?) (?:or|vs\\.?|versus) (.+)",
            "(.+?) (?:vs\\.?|versus) (.+)",
            "(.+?) or (.+?) which is better"
        ]
        for pattern in patterns {
            if let pair = capturePair(pattern: pattern, in: query) {
                return pair
            }
        }
        return nil
    }

    private static func capturePair(pattern: String, in text: String) -> (String, String)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 3,
              let first = Range(match.range(at: 1), in: text),
              let second = Range(match.range(at: 2), in: text) else {
            return nil
        }
        return (String(text[first]), String(text[second]))
    }

    private static func cleanEntity(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "?.!,;:\"'"))
        while value.lowercased().hasPrefix("the ") {
            value.removeFirst(4)
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var words = value.split(separator: " ").map(String.init)
        let trailingNoise: Set<String> = ["review", "reviews", "comparison", "compare", "specs", "specifications"]
        while words.count > 1, let last = words.last, trailingNoise.contains(last.lowercased()) {
            words.removeLast()
        }
        if words.count > 10 {
            words = Array(words.prefix(10))
        }
        return words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func deduplicateSearches(_ searches: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for query in searches {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static func tokenize(_ text: String) -> Set<String> {
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "are", "was",
            "were", "have", "has", "had", "not", "but", "you", "your", "what",
            "which", "how", "who", "when", "where", "why", "about", "into",
            "over", "under", "than", "then", "its", "their", "they", "them",
            "more", "most", "some", "any", "can", "will", "would", "should",
            "could", "does", "did", "doing", "been", "being", "also", "just"
        ]
        let lower = text.lowercased()
        var terms = Set<String>()
        var current = ""
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.append(contentsOf: String(scalar))
            } else if !current.isEmpty {
                if current.count >= 3, !stopWords.contains(current) {
                    terms.insert(current)
                }
                current = ""
            }
        }
        if !current.isEmpty, current.count >= 3, !stopWords.contains(current) {
            terms.insert(current)
        }
        return terms
    }

    static func keyTerms(for plan: Plan) -> Set<String> {
        var terms = tokenize(plan.originalQuery)
        for entity in plan.entities {
            terms.formUnion(tokenize(entity))
        }
        if plan.isComparison {
            terms.formUnion(comparisonAspects)
            terms.formUnion(["latest", "flagship", "compare", "difference", "differences"])
        }
        return terms
    }

    /// Distinctive words of an entity, excluding generic question/aspect words
    /// like "review" or "latest" that should not make two products look alike.
    static func entityTokens(_ entity: String) -> Set<String> {
        let genericWords: Set<String> = [
            "latest", "flagship", "new", "current", "best", "phone", "smartphone",
            "device", "model", "models", "compare", "comparison", "difference",
            "differences", "versus", "specs", "specifications"
        ]
        let generic = genericWords.union(comparisonAspects)
        let tokens = tokenize(entity)
        let filtered = tokens.subtracting(generic)
        return filtered.isEmpty ? tokens : filtered
    }
}

// MARK: - Evidence extraction

enum ResearchEvidence {
    private static let minimumPassageLength = 25
    private static let maximumPassageLength = 700

    /// Splits extracted page text into paragraph-sized passages and scores them
    /// against the original question, entities and comparison aspects.
    static func selectPassages(
        from text: String,
        plan: ResearchPlanner.Plan,
        maxPassages: Int = 2
    ) -> [String] {
        let candidates = passages(from: text)
        guard !candidates.isEmpty else { return [] }
        let terms = ResearchPlanner.keyTerms(for: plan)
        let aspects = Set(ResearchPlanner.comparisonAspects)
        let entityTokens = plan.entities.map { ResearchPlanner.entityTokens($0) }.filter { !$0.isEmpty }

        let scored: [(index: Int, text: String, score: Double)] = candidates.enumerated().map { index, passage in
            let tokens = ResearchPlanner.tokenize(passage)
            let overlap = Double(tokens.intersection(terms).count)
            let aspectMatches = Double(tokens.intersection(aspects).count)
            let entityMatches = Double(entityTokens.filter { !$0.intersection(tokens).isEmpty }.count)
            let positionBonus = index == 0 ? 0.5 : 0.0
            let score = overlap * 1.5 + aspectMatches * 0.75 + entityMatches * 3.0 + positionBonus
            return (index, passage, score)
        }

        let ranked = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }

        var chosen: [(index: Int, text: String)] = []
        let hasRelevant = ranked.first.map { $0.score > 0.5 } ?? false
        let pool = hasRelevant ? ranked : scored.map { (index: $0.index, text: $0.text, score: 0.0) }

        for item in pool where chosen.count < maxPassages {
            guard item.text.count >= minimumPassageLength || chosen.isEmpty else { continue }
            if chosen.contains(where: { nearDuplicate($0.text, item.text) }) { continue }
            chosen.append((index: item.index, text: item.text))
        }
        if chosen.isEmpty {
            chosen = candidates.prefix(maxPassages).enumerated().map { (index: $0.offset, text: $0.element) }
        }
        return chosen.sorted { $0.index < $1.index }.map { $0.text }
    }

    static func passages(from text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var result: [String] = []
        var shortLines: [String] = []

        func appendChunk(_ raw: String) {
            let chunk = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !chunk.isEmpty else { return }
            if chunk.count >= minimumPassageLength {
                result.append(chunk.truncated(to: maximumPassageLength))
            } else {
                shortLines.append(chunk)
            }
        }

        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.count <= maximumPassageLength {
                appendChunk(line)
                continue
            }
            let sentenceSplit = line.replacingRegex("([.!?])\\s+", with: "$1\n")
            var buffer = ""
            for rawSentence in sentenceSplit.components(separatedBy: "\n") {
                let sentence = rawSentence.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !sentence.isEmpty else { continue }
                if sentence.count > maximumPassageLength {
                    if !buffer.isEmpty {
                        appendChunk(buffer)
                        buffer = ""
                    }
                    appendWordChunks(sentence, into: &result)
                } else if buffer.count + sentence.count + 1 <= maximumPassageLength {
                    buffer += buffer.isEmpty ? sentence : " " + sentence
                } else {
                    appendChunk(buffer)
                    buffer = sentence
                }
            }
            if !buffer.isEmpty { appendChunk(buffer) }
        }
        if result.isEmpty {
            for line in shortLines.prefix(4) {
                result.append(line.truncated(to: maximumPassageLength))
            }
        }
        return result
    }

    private static func appendWordChunks(_ text: String, into result: inout [String]) {
        var current = ""
        for word in text.split(separator: " ") {
            let piece = String(word)
            if current.count + piece.count + 1 > maximumPassageLength {
                if !current.isEmpty { result.append(current) }
                current = piece
            } else {
                current += current.isEmpty ? piece : " " + piece
            }
        }
        if !current.isEmpty { result.append(current) }
    }

    private static func nearDuplicate(_ lhs: String, _ rhs: String) -> Bool {
        let left = ResearchPlanner.tokenize(lhs)
        let right = ResearchPlanner.tokenize(rhs)
        guard !left.isEmpty, !right.isEmpty else { return lhs == rhs }
        let union = left.union(right)
        let intersection = left.intersection(right)
        return Double(intersection.count) / Double(max(1, union.count)) > 0.75
    }
}

// MARK: - Service

enum ResearchError: LocalizedError {
    case noResults
    case noReadableSources

    var errorDescription: String? {
        switch self {
        case .noResults:
            return "No web search results were found for that question. Try rephrasing it."
        case .noReadableSources:
            return "The pages found could not be read. Try a different question or search provider."
        }
    }
}

struct ResearchSource: Equatable, Sendable {
    let number: Int
    let title: String
    let url: String
    let domain: String
    let passages: [String]
}

struct ResearchResult: Equatable, Sendable {
    let query: String
    let searches: [String]
    let sources: [ResearchSource]
    let evidenceCharacters: Int
}

struct ResearchService: Sendable {
    typealias SearchOperation = @Sendable (_ query: String, _ maxResults: Int) async throws -> [SearchResult]
    typealias FetchOperation = @Sendable (_ url: String, _ maxChars: Int) async throws -> FetchedPage

    let search: SearchOperation
    let fetch: FetchOperation

    init(config: ToolRuntimeConfig, search: SearchOperation? = nil, fetch: FetchOperation? = nil) {
        self.search = search ?? { query, maxResults in
            let service = WebSearchService(
                provider: config.provider,
                braveAPIKey: config.braveAPIKey,
                tavilyAPIKey: config.tavilyAPIKey
            )
            return try await service.search(query: query, maxResults: maxResults)
        }
        self.fetch = fetch ?? { url, maxChars in
            try await PageFetcher.fetch(urlString: url, maxChars: maxChars)
        }
    }

    private struct RankedResult: Sendable {
        let result: SearchResult
        let queryIndex: Int
        let score: Double
    }

    func run(query: String, maxSources: Int = 4, now: Date = Date()) async throws -> ResearchResult {
        let plan = ResearchPlanner.plan(query: query, now: now)
        let sourceLimit = min(max(maxSources, 2), 6)
        let selected: [RankedResult]

        if let directURL = plan.directURL {
            let host = URL(string: directURL)?.host ?? directURL
            selected = [
                RankedResult(
                    result: SearchResult(title: host, url: directURL, snippet: ""),
                    queryIndex: 0,
                    score: 1
                )
            ]
        } else {
            let tagged = try await searchAll(queries: plan.searches)
            guard !tagged.isEmpty else { throw ResearchError.noResults }
            selected = selectSources(from: tagged, plan: plan, limit: sourceLimit)
            guard !selected.isEmpty else { throw ResearchError.noResults }
        }

        let fetched = await fetchAll(selected)
        var sources: [ResearchSource] = []
        for (index, item) in selected.enumerated() {
            let page = fetched[index]
            let title: String
            let urlString: String
            let domain: String
            var passages: [String] = []

            if let page {
                title = page.title
                urlString = page.url.absoluteString
                let host = page.url.host ?? ""
                domain = host.replacingOccurrences(of: "www.", with: "")
                passages = ResearchEvidence.selectPassages(from: page.text, plan: plan)
            } else {
                title = item.result.title
                urlString = item.result.url
                domain = URL(string: item.result.url)?.host?.replacingOccurrences(of: "www.", with: "") ?? ""
                if !item.result.snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    passages = [item.result.snippet.truncated(to: 500)]
                }
            }

            if passages.isEmpty {
                if plan.directURL != nil { throw ResearchError.noReadableSources }
                continue
            }
            guard URL(string: urlString) != nil else { continue }
            let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? domain : title
            sources.append(ResearchSource(
                number: sources.count + 1,
                title: resolvedTitle,
                url: urlString,
                domain: domain,
                passages: passages
            ))
        }

        guard !sources.isEmpty else { throw ResearchError.noReadableSources }
        let evidenceCharacters = sources.reduce(0) { total, source in
            total + source.passages.reduce(0) { $0 + $1.count }
        }
        return ResearchResult(
            query: plan.originalQuery,
            searches: plan.searches,
            sources: sources,
            evidenceCharacters: evidenceCharacters
        )
    }

    private func searchAll(queries: [String]) async throws -> [(queryIndex: Int, result: SearchResult)] {
        let operation = search
        return await withTaskGroup(of: (Int, [SearchResult]).self) { group in
            for (index, query) in queries.enumerated() {
                group.addTask {
                    let results = (try? await operation(query, 5)) ?? []
                    return (index, results)
                }
            }
            var tagged: [(queryIndex: Int, result: SearchResult)] = []
            for await (index, results) in group {
                for result in results {
                    tagged.append((queryIndex: index, result: result))
                }
            }
            return tagged.sorted { $0.queryIndex < $1.queryIndex }
        }
    }

    private func fetchAll(_ selected: [RankedResult]) async -> [FetchedPage?] {
        let operation = fetch
        let urls = selected.map(\.result.url)
        var pages = Array<FetchedPage?>(repeating: nil, count: urls.count)
        await withTaskGroup(of: (Int, FetchedPage?).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    let page = try? await operation(url, 12_000)
                    return (index, page)
                }
            }
            for await (index, page) in group {
                pages[index] = page
            }
        }
        return pages
    }

    private func selectSources(
        from tagged: [(queryIndex: Int, result: SearchResult)],
        plan: ResearchPlanner.Plan,
        limit: Int
    ) -> [RankedResult] {
        let terms = ResearchPlanner.keyTerms(for: plan)
        let aspects = Set(ResearchPlanner.comparisonAspects)

        func matchesEntity(_ text: String, _ tokens: Set<String>, _ entity: String) -> Bool {
            let target = ResearchPlanner.entityTokens(entity)
            if !target.isEmpty {
                return !target.intersection(tokens).isEmpty
            }
            return text.lowercased().contains(entity.lowercased())
        }

        let preferredDomains: Set<String> = [
            "theverge.com", "engadget.com", "cnet.com", "tomsguide.com",
            "techradar.com", "gsmarena.com", "notebookcheck.net", "rtings.com",
            "wired.com", "arstechnica.com", "reuters.com", "bbc.com", "bbc.co.uk",
            "nytimes.com", "theguardian.com", "wikipedia.org", "apple.com", "samsung.com"
        ]

        var seenURLs = Set<String>()
        var ranked: [RankedResult] = []
        for (queryIndex, result) in tagged {
            let normalizedURL = result.url.lowercased()
            guard seenURLs.insert(normalizedURL).inserted else { continue }
            let host = URL(string: result.url)?.host?.lowercased().replacingOccurrences(of: "www.", with: "") ?? ""
            let text = "\(result.title) \(result.snippet) \(result.url)"
            let tokens = ResearchPlanner.tokenize(text)
            let overlap = Double(tokens.intersection(terms).count)
            let aspectMatches = Double(tokens.intersection(aspects).count)
            let entityMatches = Double(plan.entities.filter {
                !$0.isEmpty && matchesEntity(text, tokens, $0)
            }.count)
            let domainBoost = preferredDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) ? 2.0 : 0.0
            let snippetBoost = result.snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.0 : 0.5
            let score = overlap + aspectMatches * 0.4 + entityMatches * 4.0 + domainBoost + snippetBoost
            ranked.append(RankedResult(result: result, queryIndex: queryIndex, score: score))
        }

        let sorted = ranked.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.queryIndex < rhs.queryIndex
        }

        var selected: [RankedResult] = []
        var seenDomains = Set<String>()

        func domain(of item: RankedResult) -> String {
            URL(string: item.result.url)?.host?.lowercased().replacingOccurrences(of: "www.", with: "") ?? ""
        }

        func add(_ item: RankedResult, enforceDomainDiversity: Bool) {
            guard selected.count < limit else { return }
            guard !selected.contains(where: { $0.result.url == item.result.url }) else { return }
            let itemDomain = domain(of: item)
            if enforceDomainDiversity, !itemDomain.isEmpty, seenDomains.contains(itemDomain) { return }
            selected.append(item)
            if !itemDomain.isEmpty { seenDomains.insert(itemDomain) }
        }

        // Make sure comparisons include evidence for both named items.
        if plan.isComparison {
            for entity in plan.entities {
                if let match = sorted.first(where: {
                    let text = "\($0.result.title) \($0.result.snippet) \($0.result.url)"
                    return matchesEntity(text, ResearchPlanner.tokenize(text), entity)
                }) {
                    add(match, enforceDomainDiversity: true)
                }
            }
        }

        for item in sorted {
            add(item, enforceDomainDiversity: true)
        }
        if selected.count < limit {
            for item in sorted {
                add(item, enforceDomainDiversity: false)
            }
        }
        return selected
    }
}
