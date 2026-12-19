import Foundation

// MARK: - Deterministic fallback planning

/// Minimal deterministic fallback used only when the model planner is
/// unavailable (for example an explicit tool call while the model is busy
/// generating). The primary research path is model-driven: the planner sees
/// observations and chooses every search, page read, and stopping point. This
/// fallback simply preserves the user's own query and splits explicit
/// comparison patterns without inferring topics or aspects from keyword lists.
enum ResearchPlanner {
    struct Plan: Equatable, Sendable {
        let originalQuery: String
        let searches: [String]
        let entities: [String]
        let aspects: [String]
        let requestedAspects: [String]
        let isComparison: Bool
        let directURL: String?
    }

    static func plan(query: String, now: Date = Date()) -> Plan {
        _ = now
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let urlString = trimmed.firstRegexGroup("(https?://[^\\s]+)"),
           let normalized = URLSafety.normalizedPublicURL(from: urlString) {
            return Plan(
                originalQuery: trimmed,
                searches: [],
                entities: [],
                aspects: [],
                requestedAspects: [],
                isComparison: false,
                directURL: normalized.absoluteString
            )
        }
        if let pair = comparisonPair(in: trimmed) {
            let left = cleanEntity(pair.0)
            let right = cleanEntity(pair.1)
            if !left.isEmpty, !right.isEmpty {
                let searches = deduplicateSearches([trimmed, left, right])
                return Plan(
                    originalQuery: trimmed,
                    searches: searches,
                    entities: [left, right],
                    aspects: [],
                    requestedAspects: [],
                    isComparison: true,
                    directURL: nil
                )
            }
        }
        return Plan(
            originalQuery: trimmed,
            searches: trimmed.isEmpty ? [] : [trimmed],
            entities: [],
            aspects: [],
            requestedAspects: [],
            isComparison: false,
            directURL: nil
        )
    }

    private static func comparisonPair(in query: String) -> (String, String)? {
        let patterns = [
            "(?:what(?:'s| is| are)?(?: the)? )?differences? between (.+?) and (.+)",
            "compare (.+?) (?:with|to|and|against|vs\\.?|versus) (.+)",
            "(.+?) compared (?:with|to) (.+)",
            "which is better[,:]? (.+?) (?:or|vs\\.?|versus) (.+)",
            "(?:is|are) (.+?) better than (.+)",
            "why (?:choose|pick|buy|prefer) (.+?) (?:over|instead of) (.+)",
            "upgrade from (.+?) to (.+)",
            "should i (?:buy|get|choose|pick) (.+?) or (.+)",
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
        if let cut = value.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?\n")) {
            value = String(value[..<cut.lowerBound])
        }
        let clauseMarkers = [" using ", " based on ", " according to ", " to give ", " and give "]
        for marker in clauseMarkers {
            if let range = value.range(of: marker, options: [.caseInsensitive]) {
                value = String(value[..<range.lowerBound])
            }
        }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: " ?!,;:\"'"))
        while value.lowercased().hasPrefix("the ") {
            value.removeFirst(4)
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var words = value.split(separator: " ").map(String.init)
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
        return terms
    }

    static func tokenCounts(_ text: String) -> [String: Int] {
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "are", "was",
            "were", "have", "has", "had", "not", "but", "you", "your", "what",
            "which", "how", "who", "when", "where", "why", "about", "into",
            "over", "under", "than", "then", "its", "their", "they", "them",
            "more", "most", "some", "any", "can", "will", "would", "should",
            "could", "does", "did", "doing", "been", "being", "also", "just"
        ]
        var counts: [String: Int] = [:]
        var current = ""
        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.append(contentsOf: String(scalar))
            } else if !current.isEmpty {
                if current.count >= 3, !stopWords.contains(current) {
                    counts[current, default: 0] += 1
                }
                current = ""
            }
        }
        if !current.isEmpty, current.count >= 3, !stopWords.contains(current) {
            counts[current, default: 0] += 1
        }
        return counts
    }

    static func jaccard(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let union = lhs.union(rhs)
        let intersection = lhs.intersection(rhs)
        return Double(intersection.count) / Double(max(1, union.count))
    }
}

// MARK: - Evidence extraction

enum ResearchEvidence {
    private static let minimumPassageLength = 30
    private static let maximumPassageLength = 450

    private struct ScoredPassage {
        let index: Int
        let text: String
        let score: Double
        let terms: Set<String>
    }

    /// Splits extracted page text into compact passages and scores them against
    /// the question, model-chosen focus details, and earlier context. Selection
    /// prefers passages that add new relevant terms instead of repeating the
    /// same point, without relying on a fixed topic lexicon.
    static func selectPassages(
        from text: String,
        terms: Set<String>,
        focusTerms: Set<String> = [],
        maxPassages: Int = 3
    ) -> [String] {
        let candidates = passages(from: text)
        guard !candidates.isEmpty else { return [] }
        let combinedTerms = terms.union(focusTerms)

        let scored: [ScoredPassage] = candidates.enumerated().map { index, passage in
            let tokens = ResearchPlanner.tokenize(passage)
            let termHits = Double(tokens.intersection(terms).count)
            let focusHits = Double(tokens.intersection(focusTerms).count)
            let hasNumber = passage.range(of: "\\d", options: .regularExpression) != nil
            let positionBonus = index == 0 ? 0.5 : max(0, 0.2 - Double(index) * 0.02)
            let score = termHits * 1.2 + focusHits * 1.8 + (hasNumber ? 0.2 : 0) + positionBonus
            return ScoredPassage(
                index: index,
                text: passage,
                score: score,
                terms: tokens.intersection(combinedTerms)
            )
        }

        let ranked = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }

        var chosen: [ScoredPassage] = []
        let hasRelevant = ranked.first.map { $0.score > 0.5 } ?? false
        let pool = hasRelevant
            ? ranked
            : scored.map { ScoredPassage(index: $0.index, text: $0.text, score: 0.0, terms: $0.terms) }

        while chosen.count < maxPassages {
            var coveredTerms = Set<String>()
            for item in chosen { coveredTerms.formUnion(item.terms) }
            var best: ScoredPassage?
            var bestScore = -Double.infinity
            for item in pool {
                if chosen.contains(where: { $0.index == item.index }) { continue }
                if chosen.contains(where: { ResearchPlanner.jaccard(
                    ResearchPlanner.tokenize($0.text),
                    ResearchPlanner.tokenize(item.text)
                ) > 0.75 }) { continue }
                guard item.text.count >= minimumPassageLength || chosen.isEmpty else { continue }
                let newTerms = Double(item.terms.subtracting(coveredTerms).count)
                let effectiveScore = item.score + newTerms * 0.9
                if effectiveScore > bestScore {
                    bestScore = effectiveScore
                    best = item
                }
            }
            guard let best else { break }
            chosen.append(best)
        }
        if chosen.isEmpty {
            let fallback = candidates.prefix(maxPassages).enumerated().map {
                ScoredPassage(index: $0.offset, text: $0.element, score: 0, terms: [])
            }
            chosen = Array(fallback)
        }
        return chosen.sorted { $0.index < $1.index }.map(\.text)
    }

    static func selectPassages(
        from text: String,
        plan: ResearchPlanner.Plan,
        maxPassages: Int = 3
    ) -> [String] {
        selectPassages(
            from: text,
            terms: ResearchPlanner.keyTerms(for: plan),
            focusTerms: [],
            maxPassages: maxPassages
        )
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

        func appendSentenceWindow(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if trimmed.count <= maximumPassageLength {
                appendChunk(trimmed)
                return
            }
            let sentenceSplit = trimmed.replacingRegex("([.!?])\\s+", with: "$1\n")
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
                } else if buffer.isEmpty {
                    buffer = sentence
                } else if buffer.count + sentence.count + 1 <= maximumPassageLength {
                    buffer += " " + sentence
                } else {
                    appendChunk(buffer)
                    buffer = sentence
                }
            }
            if !buffer.isEmpty { appendChunk(buffer) }
        }

        var shortBuffer = ""
        func flushShortBuffer() {
            let buffered = shortBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            shortBuffer = ""
            guard !buffered.isEmpty else { return }
            if buffered.count >= minimumPassageLength {
                result.append(buffered.truncated(to: maximumPassageLength))
            } else {
                shortLines.append(buffered)
            }
        }

        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.count < minimumPassageLength {
                shortBuffer += shortBuffer.isEmpty ? line : " | " + line
                if shortBuffer.count >= maximumPassageLength / 2 {
                    flushShortBuffer()
                }
                continue
            }
            flushShortBuffer()
            appendSentenceWindow(line)
        }
        flushShortBuffer()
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

    static func contentSignature(from text: String) -> Set<String> {
        ResearchPlanner.tokenize(String(text.prefix(2800)))
    }
}

// MARK: - Service

enum ResearchError: LocalizedError {
    case noResults
    case noReadableSources
    case notNeeded

    var errorDescription: String? {
        switch self {
        case .noResults:
            return "No web search results were found for that question. Try rephrasing it."
        case .noReadableSources:
            return "The pages found could not be read. Try a different question or search provider."
        case .notNeeded:
            return "No web research was needed for this question."
        }
    }
}

struct ResearchSource: Codable, Hashable, Sendable {
    let number: Int
    let title: String
    let url: String
    let domain: String
    let published: String?
    let passages: [String]
}

struct ResearchHighlight: Codable, Hashable, Sendable {
    let aspect: String
    let sourceNumber: Int
    let text: String
}

struct ResearchTraceEvent: Codable, Hashable, Sendable {
    let timestamp: Date
    let phase: String
    let detail: String
}

struct ResearchPlanStep: Equatable, Sendable {
    let thought: String
    let searchQueries: [String]
    let fetchURLs: [String]
    let done: Bool
    let focus: [String]
    let missing: [String]
    let notes: [String]
    let entities: [String]

    init(
        thought: String = "",
        searchQueries: [String] = [],
        fetchURLs: [String] = [],
        done: Bool = false,
        focus: [String] = [],
        missing: [String] = [],
        notes: [String] = [],
        entities: [String] = []
    ) {
        self.thought = thought
        self.searchQueries = searchQueries
        self.fetchURLs = fetchURLs
        self.done = done
        self.focus = focus
        self.missing = missing
        self.notes = notes
        self.entities = entities
    }
}

/// Compact, model-readable view of the agent state at each research step.
struct ResearchObservation: Sendable {
    let question: String
    let conversationContext: String
    let round: Int
    let maxRounds: Int
    let remainingSeconds: Int
    let today: String
    let entities: [String]
    let requestedAspects: [String]
    let focus: [String]
    let missing: [String]
    let modelNotes: [String]
    let missingAspects: [String]
    let missingEntities: [String]
    let searches: [String]
    let sourceSummaries: [String]
    let resultSummaries: [String]
}

struct ResearchResult: Codable, Hashable, Sendable {
    let query: String
    let entities: [String]
    let searches: [String]
    let aspects: [String]
    /// Aspects explicitly requested by the user (as opposed to default
    /// comparison aspects used only for scoring).
    let requestedAspects: [String]?
    let highlights: [ResearchHighlight]
    let sources: [ResearchSource]
    let evidenceCharacters: Int
    var trace: [ResearchTraceEvent]

    init(
        query: String,
        entities: [String],
        searches: [String],
        aspects: [String],
        requestedAspects: [String]? = nil,
        highlights: [ResearchHighlight],
        sources: [ResearchSource],
        evidenceCharacters: Int,
        trace: [ResearchTraceEvent] = []
    ) {
        self.query = query
        self.entities = entities
        self.searches = searches
        self.aspects = aspects
        self.requestedAspects = requestedAspects
        self.highlights = highlights
        self.sources = sources
        self.evidenceCharacters = evidenceCharacters
        self.trace = trace
    }
}

/// Inputs for one research run. `conversationContext` and `previousResearch`
/// let the model planner understand follow-ups; `autoMode` is true when the
/// harness itself is deciding whether web research is needed before a chat turn.
struct ResearchRequest: Sendable {
    let question: String
    let conversationContext: String
    let fallbackQuery: String
    let previousResearch: ResearchResult?
    let maxSources: Int
    let compact: Bool
    let evidenceBudgetCharacters: Int
    let now: Date
    let autoMode: Bool
    let maxRounds: Int

    init(
        question: String,
        conversationContext: String = "",
        fallbackQuery: String? = nil,
        previousResearch: ResearchResult? = nil,
        maxSources: Int = 4,
        compact: Bool = false,
        evidenceBudgetCharacters: Int = 9000,
        now: Date = Date(),
        autoMode: Bool = false,
        maxRounds: Int? = nil
    ) {
        self.question = question
        self.conversationContext = conversationContext
        self.fallbackQuery = fallbackQuery ?? question
        self.previousResearch = previousResearch
        self.maxSources = maxSources
        self.compact = compact
        self.evidenceBudgetCharacters = evidenceBudgetCharacters
        self.now = now
        self.autoMode = autoMode
        self.maxRounds = maxRounds ?? (compact ? 3 : 4)
    }
}

struct ResearchService: Sendable {
    typealias SearchOperation = @Sendable (_ query: String, _ maxResults: Int) async throws -> [SearchResult]
    typealias FetchOperation = @Sendable (_ url: String, _ maxChars: Int) async throws -> FetchedPage

    let search: SearchOperation
    let fetch: FetchOperation
    let cache: ResearchCache?

    init(
        config: ToolRuntimeConfig,
        search: SearchOperation? = nil,
        fetch: FetchOperation? = nil,
        cache: ResearchCache? = ResearchCache.shared
    ) {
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
        self.cache = cache
    }

    private struct RankedResult: Sendable {
        let result: SearchResult
        let queryIndex: Int
        let score: Double
    }

    func run(
        query: String,
        maxSources: Int = 4,
        compact: Bool = false,
        evidenceBudgetCharacters: Int = 9000,
        now: Date = Date(),
        onProgress: @escaping @Sendable (String) -> Void = { _ in },
        planner: (@Sendable (ResearchObservation) async -> ResearchPlanStep?)? = nil
    ) async throws -> ResearchResult {
        try await run(
            request: ResearchRequest(
                question: query,
                maxSources: maxSources,
                compact: compact,
                evidenceBudgetCharacters: evidenceBudgetCharacters,
                now: now,
                autoMode: false
            ),
            onProgress: onProgress,
            planner: planner
        )
    }

    func run(
        request: ResearchRequest,
        onProgress: @escaping @Sendable (String) -> Void = { _ in },
        planner: (@Sendable (ResearchObservation) async -> ResearchPlanStep?)? = nil
    ) async throws -> ResearchResult {
        let startedAt = Date()
        let deadline = startedAt.addingTimeInterval(24)
        let safeBudget = max(1200, request.evidenceBudgetCharacters)
        let currentYear = Calendar(identifier: .gregorian).component(.year, from: request.now)
        let fallbackPlan = ResearchPlanner.plan(query: request.fallbackQuery, now: request.now)
        let maxTotalSources = min(max(request.maxSources, 2), request.compact ? 3 : 6)
        let newSourceLimit = maxTotalSources + (request.compact ? 1 : 2)
        let maxRounds = max(1, request.maxRounds)
        let question = request.question.trimmingCharacters(in: .whitespacesAndNewlines)
        var allSearches: [String] = request.previousResearch?.searches ?? []
        var entities: [String] = request.previousResearch?.entities ?? []
        var focus: [String] = request.previousResearch?.aspects ?? []
        var modelNotes: [String] = []
        var missing: [String] = []
        var trace: [ResearchTraceEvent] = []

        func record(_ phase: String, _ detail: String) {
            trace.append(ResearchTraceEvent(timestamp: Date(), phase: phase, detail: detail))
        }

        record("start", "Question: \(question.truncated(to: 240))")

        var sources: [ResearchSource] = []
        var highlights: [ResearchHighlight] = []
        var seenURLs = Set<String>()
        var contentSignatures: [Set<String>] = []
        if let previous = request.previousResearch {
            for source in previous.sources where seenURLs.insert(source.url.lowercased()).inserted {
                sources.append(source)
            }
            highlights = previous.highlights
            for source in previous.sources {
                let signature = ResearchEvidence.contentSignature(from: source.passages.joined(separator: " "))
                if !signature.isEmpty { contentSignatures.append(signature) }
            }
            if !sources.isEmpty {
                record("state", "Continuing with \(sources.count) previously read sources")
            }
        }

        let sourceBudget = max(600, Int(Double(safeBudget) * 0.7))
        let perSourceBudget = max(180, sourceBudget / max(1, maxTotalSources))
        let maxPassages = max(1, min(request.compact ? 2 : 3, perSourceBudget / 230))
        let passageCharLimit = max(140, min(450, perSourceBudget / max(1, maxPassages)))

        var latestSearchResults: [SearchResult] = []
        var sawSearchResults = false
        var attemptedFetch = false
        var sourcesAddedThisRun = 0
        var round = 0

        while round < maxRounds {
            if Task.isCancelled { throw CancellationError() }
            if Date() >= deadline {
                record("budget", "Time budget reached before next research step")
                break
            }
            let remainingSeconds = max(1, Int(deadline.timeIntervalSinceNow))
            let observation = makeObservation(
                question: question,
                conversationContext: request.conversationContext,
                round: round,
                maxRounds: maxRounds,
                remainingSeconds: remainingSeconds,
                today: request.now,
                entities: entities,
                focus: focus,
                missing: missing,
                modelNotes: modelNotes,
                searches: allSearches,
                sources: sources,
                searchResults: latestSearchResults
            )

            var queries: [String] = []
            var urls: [String] = []
            var finishNow = false

            if let planner {
                onProgress(round == 0 ? "Planning research…" : "Planning next research step…")
                if let step = await planner(observation) {
                    let thought = step.thought.trimmingCharacters(in: .whitespacesAndNewlines)
                    queries = Self.cleanedQueries(step.searchQueries, existing: allSearches, limit: round == 0 ? 4 : 3)
                    urls = Self.cleanedURLs(step.fetchURLs, existing: sources.map(\.url), limit: 2)
                    let stepFocus = Self.cleanedStrings(step.focus, limit: 6, maxLength: 72)
                    if !stepFocus.isEmpty {
                        focus = Self.mergedStrings(focus, stepFocus, limit: 6)
                    }
                    let stepEntities = Self.cleanedStrings(step.entities, limit: 6, maxLength: 60)
                    if !stepEntities.isEmpty {
                        entities = Self.mergedStrings(entities, stepEntities, limit: 6)
                    }
                    let stepMissing = Self.cleanedStrings(step.missing, limit: 5, maxLength: 140)
                    if !stepMissing.isEmpty {
                        missing = stepMissing
                    } else if step.done {
                        missing = []
                    }
                    let stepNotes = Self.cleanedStrings(step.notes, limit: 4, maxLength: 220)
                    if !stepNotes.isEmpty {
                        modelNotes = Array((modelNotes + stepNotes).suffix(8))
                    }
                    let querySummary = queries.isEmpty ? "none" : queries.joined(separator: " | ")
                    let urlSummary = urls.isEmpty ? "none" : urls.joined(separator: " | ")
                    let focusSummary = stepFocus.isEmpty ? "none" : stepFocus.joined(separator: ", ")
                    let missingSummary = stepMissing.isEmpty ? "none" : stepMissing.joined(separator: ", ")
                    record(
                        "model-plan",
                        "Thought: \(thought.isEmpty ? "(none)" : thought) | searches: \(querySummary) | fetch: \(urlSummary) | focus: \(focusSummary) | missing: \(missingSummary) | done: \(step.done)"
                    )
                    if queries.isEmpty && urls.isEmpty {
                        if step.done {
                            if round == 0 {
                                if request.autoMode {
                                    record("agent-finish", "Planner decided no web research is needed.")
                                    throw ResearchError.notNeeded
                                }
                                record("fallback-plan", "Planner declined the explicit research call; using the user query directly.")
                                if entities.isEmpty { entities = fallbackPlan.entities }
                                queries = Self.cleanedQueries(fallbackPlan.searches, existing: allSearches, limit: 4)
                                if let directURL = fallbackPlan.directURL {
                                    urls = [directURL]
                                }
                            } else {
                                record("agent-finish", "Planner decided the evidence is sufficient.")
                                finishNow = true
                            }
                        } else if round == 0 {
                            if request.autoMode {
                                record("fallback-plan", "Planner returned no actionable plan; leaving research to the chat agent.")
                                throw ResearchError.notNeeded
                            }
                            record("fallback-plan", "Planner returned no actions; using the user query directly.")
                            if entities.isEmpty { entities = fallbackPlan.entities }
                            queries = Self.cleanedQueries(fallbackPlan.searches, existing: allSearches, limit: 4)
                            if let directURL = fallbackPlan.directURL {
                                urls = [directURL]
                            }
                        } else if !missing.isEmpty && round + 1 < maxRounds {
                            let rescue = "\(question) \(missing.prefix(2).joined(separator: " "))"
                            queries = Self.cleanedQueries([rescue], existing: allSearches, limit: 1)
                            if queries.isEmpty {
                                finishNow = true
                            } else {
                                record("agent-rescue", "Planner listed missing details without an action; searching for them.")
                            }
                        } else {
                            finishNow = true
                        }
                    }
                } else if round == 0 {
                    if request.autoMode {
                        record("agent-finish", "Model planner unavailable; leaving research to the chat agent's tools.")
                        throw ResearchError.notNeeded
                    }
                    record("fallback-plan", "Model planner unavailable; using the user query directly.")
                    if entities.isEmpty { entities = fallbackPlan.entities }
                    queries = Self.cleanedQueries(fallbackPlan.searches, existing: allSearches, limit: 4)
                    if let directURL = fallbackPlan.directURL {
                        urls = [directURL]
                    }
                } else {
                    record("agent-finish", "Model planner unavailable for another round; keeping current evidence.")
                    finishNow = true
                }
            } else if round == 0 {
                if request.autoMode {
                    record("agent-finish", "No model planner configured; leaving research to the chat agent's tools.")
                    throw ResearchError.notNeeded
                }
                record("fallback-plan", "No model planner configured; using the user query directly.")
                if entities.isEmpty { entities = fallbackPlan.entities }
                queries = Self.cleanedQueries(fallbackPlan.searches, existing: allSearches, limit: 4)
                if let directURL = fallbackPlan.directURL {
                    urls = [directURL]
                }
            } else {
                finishNow = true
            }

            if finishNow { break }
            if queries.isEmpty && urls.isEmpty { break }

            let tagged: [(queryIndex: Int, result: SearchResult)]
            if queries.isEmpty {
                tagged = []
            } else {
                onProgress(queries.count == 1 ? "Searching…" : "Searching \(queries.count) queries…")
                tagged = await searchAll(queries: queries)
                allSearches.append(contentsOf: queries)
                latestSearchResults = tagged.map(\.result)
                if !tagged.isEmpty { sawSearchResults = true }
                record("search", "\(tagged.count) results for \(queries.count) queries")
            }

            let remainingSourceBudget = max(0, newSourceLimit - sourcesAddedThisRun)
            if remainingSourceBudget <= 0 {
                record("budget", "Source budget reached")
                break
            }
            let fetchLimit = round == 0 ? min(maxTotalSources, remainingSourceBudget) : min(3, remainingSourceBudget)
            let existingURLs = Set(sources.map { $0.url.lowercased() })
            let terms = researchTerms(
                question: question,
                focus: focus,
                entities: entities,
                context: request.conversationContext
            )
            var targets: [RankedResult] = []
            for urlString in urls where targets.count < fetchLimit {
                guard !existingURLs.contains(urlString.lowercased()),
                      let url = URL(string: urlString) else { continue }
                let host = url.host?.replacingOccurrences(of: "www.", with: "") ?? urlString
                targets.append(RankedResult(
                    result: SearchResult(title: host, url: urlString, snippet: ""),
                    queryIndex: -1,
                    score: 100
                ))
            }
            if !tagged.isEmpty, targets.count < fetchLimit {
                let targetURLs = Set(targets.map { $0.result.url.lowercased() })
                let selected = selectSources(
                    from: tagged,
                    terms: terms,
                    limit: fetchLimit - targets.count,
                    currentYear: currentYear
                ).filter {
                    !targetURLs.contains($0.result.url.lowercased())
                        && !existingURLs.contains($0.result.url.lowercased())
                }
                targets.append(contentsOf: selected)
            }
            if targets.isEmpty {
                record("agent-finish", "No new pages to read for this step.")
                break
            }

            attemptedFetch = true
            onProgress("Reading \(targets.count) \(targets.count == 1 ? "page" : "pages")…")
            let fetched = await fetchAll(targets)
            var focusTerms = Set<String>()
            for item in focus {
                focusTerms.formUnion(ResearchPlanner.tokenize(item))
            }
            var addedThisRound = 0
            for (index, item) in targets.enumerated() {
                let page = fetched[index]
                let title: String
                let urlString: String
                let domain: String
                let published: String?
                var passages: [String] = []

                if let page {
                    let urlKey = page.url.absoluteString.lowercased()
                    if existingURLs.contains(urlKey) || sources.contains(where: { $0.url.lowercased() == urlKey }) {
                        continue
                    }
                    let signature = ResearchEvidence.contentSignature(from: page.text)
                    if !contentSignatures.isEmpty, !signature.isEmpty,
                       contentSignatures.contains(where: { ResearchPlanner.jaccard($0, signature) > 0.68 }) {
                        continue
                    }
                    if !signature.isEmpty { contentSignatures.append(signature) }
                    title = page.title
                    urlString = page.url.absoluteString
                    let host = page.url.host ?? ""
                    domain = host.replacingOccurrences(of: "www.", with: "")
                    published = page.publishedDate
                    passages = ResearchEvidence.selectPassages(
                        from: page.text,
                        terms: terms,
                        focusTerms: focusTerms,
                        maxPassages: maxPassages
                    ).map { $0.truncated(to: passageCharLimit) }
                } else {
                    guard item.queryIndex >= 0 else { continue }
                    title = item.result.title
                    urlString = item.result.url
                    if existingURLs.contains(urlString.lowercased()) || sources.contains(where: { $0.url.lowercased() == urlString.lowercased() }) {
                        continue
                    }
                    domain = URL(string: urlString)?.host?.replacingOccurrences(of: "www.", with: "") ?? ""
                    published = nil
                    if !item.result.snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        passages = [item.result.snippet.truncated(to: 500)]
                    }
                }

                if passages.isEmpty { continue }
                guard URL(string: urlString) != nil else { continue }
                let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? domain : title
                sources.append(ResearchSource(
                    number: sources.count + 1,
                    title: resolvedTitle,
                    url: urlString,
                    domain: domain,
                    published: published,
                    passages: passages
                ))
                sourcesAddedThisRun += 1
                addedThisRound += 1
            }

            let highlightAspectCount = min(max(1, focus.count), request.compact ? 3 : 5)
            let highlightCharLimit = max(
                120,
                min(380, max(1, Int(Double(safeBudget) * 0.3) / max(1, highlightAspectCount * 2)))
            )
            let newHighlights = buildHighlights(
                sources: sources,
                focus: focus,
                compact: request.compact,
                maxChars: highlightCharLimit
            )
            if !newHighlights.isEmpty { highlights = newHighlights }
            record(
                "round",
                "Round \(round + 1): read \(addedThisRound) new pages, \(sources.count) sources total, \(highlights.count) highlights"
            )

            round += 1
            if planner == nil { break }
            if round >= maxRounds { break }
        }

        if sources.isEmpty {
            record("finish", "No readable evidence was found.")
            if attemptedFetch || sawSearchResults {
                throw ResearchError.noReadableSources
            }
            throw ResearchError.noResults
        }

        let evidenceCharacters = sources.reduce(0) { total, source in
            total + source.passages.reduce(0) { $0 + $1.count }
        }
        record("evidence", "Selected \(sources.count) sources, \(highlights.count) highlights, \(evidenceCharacters) chars")
        return ResearchResult(
            query: question,
            entities: entities,
            searches: allSearches,
            aspects: focus,
            requestedAspects: focus,
            highlights: highlights,
            sources: sources,
            evidenceCharacters: evidenceCharacters,
            trace: trace
        )
    }

    private func researchTerms(
        question: String,
        focus: [String],
        entities: [String],
        context: String
    ) -> Set<String> {
        var terms = ResearchPlanner.tokenize(question)
        if !focus.isEmpty {
            terms.formUnion(ResearchPlanner.tokenize(focus.joined(separator: " ")))
        }
        if !entities.isEmpty {
            terms.formUnion(ResearchPlanner.tokenize(entities.joined(separator: " ")))
        }
        if !context.isEmpty {
            terms.formUnion(ResearchPlanner.tokenize(String(context.suffix(1200))))
        }
        return terms
    }

    private static func cleanedStrings(_ values: [String], limit: Int, maxLength: Int = 80) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in values {
            let trimmed = raw
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let clipped = String(trimmed.prefix(maxLength))
            guard !clipped.isEmpty else { continue }
            if seen.insert(clipped.lowercased()).inserted {
                result.append(clipped)
            }
            if result.count >= limit { break }
        }
        return result
    }

    private static func cleanedQueries(_ values: [String], existing: [String], limit: Int) -> [String] {
        var seen = Set(existing.map { $0.lowercased() })
        var result: [String] = []
        for raw in values {
            let trimmed = raw
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { continue }
            let clipped = String(trimmed.prefix(180))
            if seen.insert(clipped.lowercased()).inserted {
                result.append(clipped)
            }
            if result.count >= limit { break }
        }
        return result
    }

    private static func cleanedURLs(_ values: [String], existing: [String], limit: Int) -> [String] {
        var seen = Set(existing.map { $0.lowercased() })
        var result: [String] = []
        for raw in values {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let normalized = URLSafety.normalizedPublicURL(from: trimmed) else { continue }
            let url = normalized.absoluteString
            if seen.insert(url.lowercased()).inserted {
                result.append(url)
            }
            if result.count >= limit { break }
        }
        return result
    }

    private static func mergedStrings(_ existing: [String], _ newValues: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in existing + newValues {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
            if result.count >= limit { break }
        }
        return result
    }

    private func makeObservation(
        question: String,
        conversationContext: String,
        round: Int,
        maxRounds: Int,
        remainingSeconds: Int,
        today: Date,
        entities: [String],
        focus: [String],
        missing: [String],
        modelNotes: [String],
        searches: [String],
        sources: [ResearchSource],
        searchResults: [SearchResult]
    ) -> ResearchObservation {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE, MMMM d, yyyy"
        let sourceSummaries = sources.prefix(6).map { source -> String in
            var line = "[\(source.number)] \(source.title) (\(source.domain)) — \(source.url)"
            if let published = source.published, !published.isEmpty {
                line += " (published \(published))"
            }
            for excerpt in source.passages.prefix(2) {
                line += "\n  \(excerpt.truncated(to: 320))"
            }
            return line
        }
        let readURLs = Set(sources.map { $0.url.lowercased() })
        var seenURLs = Set<String>()
        var resultSummaries: [String] = []
        for result in searchResults where seenURLs.insert(result.url.lowercased()).inserted
            && !readURLs.contains(result.url.lowercased()) {
            if resultSummaries.count >= 10 { break }
            resultSummaries.append("\(result.title) — \(result.url) — \(result.snippet.truncated(to: 180))")
        }
        return ResearchObservation(
            question: question,
            conversationContext: conversationContext.truncated(to: 1600),
            round: round,
            maxRounds: maxRounds,
            remainingSeconds: remainingSeconds,
            today: formatter.string(from: today),
            entities: entities,
            requestedAspects: focus,
            focus: focus,
            missing: missing,
            modelNotes: modelNotes,
            missingAspects: missing,
            missingEntities: [],
            searches: searches,
            sourceSummaries: sourceSummaries,
            resultSummaries: resultSummaries
        )
    }

    private func buildHighlights(
        sources: [ResearchSource],
        focus: [String],
        compact: Bool,
        maxChars: Int
    ) -> [ResearchHighlight] {
        let focusItems = Array(focus.prefix(compact ? 3 : 5))
        guard !focusItems.isEmpty else { return [] }
        var highlights: [ResearchHighlight] = []
        for item in focusItems {
            let terms = ResearchPlanner.tokenize(item)
            guard !terms.isEmpty else { continue }
            var candidates: [(source: ResearchSource, text: String, score: Double)] = []
            for source in sources {
                for passage in source.passages {
                    let tokens = ResearchPlanner.tokenize(passage)
                    let hits = tokens.intersection(terms).count
                    guard hits > 0 else { continue }
                    let phraseBonus = passage.lowercased().contains(item.lowercased()) ? 2.0 : 0.0
                    candidates.append((source, passage, Double(hits) * 2.0 + phraseBonus))
                }
            }
            candidates.sort { $0.score > $1.score }
            var usedSources = Set<Int>()
            for candidate in candidates {
                guard usedSources.count < 2 else { break }
                guard usedSources.insert(candidate.source.number).inserted else { continue }
                highlights.append(ResearchHighlight(
                    aspect: item,
                    sourceNumber: candidate.source.number,
                    text: candidate.text.truncated(to: maxChars)
                ))
            }
        }
        return highlights
    }

    private func searchAll(queries: [String]) async -> [(queryIndex: Int, result: SearchResult)] {
        let operation = search
        let cache = self.cache
        return await withTaskGroup(of: (Int, [SearchResult]).self) { group in
            for (index, query) in queries.enumerated() {
                group.addTask {
                    if let cached = await cache?.searchResults(for: query, maxResults: 5) {
                        return (index, cached)
                    }
                    let results = await Self.withTimeout(seconds: 8) {
                        try await operation(query, 5)
                    } ?? []
                    if !results.isEmpty {
                        await cache?.storeSearch(results, for: query, maxResults: 5)
                    }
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
        let cache = self.cache
        let urls = selected.map(\.result.url)
        var pages = Array<FetchedPage?>(repeating: nil, count: urls.count)
        await withTaskGroup(of: (Int, FetchedPage?).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    if let cached = await cache?.page(for: url, maxChars: 12_000) {
                        return (index, cached)
                    }
                    let page = await Self.withTimeout(seconds: 10) {
                        try await operation(url, 12_000)
                    }
                    if let page {
                        await cache?.storePage(page, for: url, maxChars: 12_000)
                    }
                    return (index, page)
                }
            }
            for await (index, page) in group {
                pages[index] = page
            }
        }
        return pages
    }

    private static func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask {
                try? await operation()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    private func selectSources(
        from tagged: [(queryIndex: Int, result: SearchResult)],
        terms: Set<String>,
        limit: Int,
        currentYear: Int
    ) -> [RankedResult] {
        func weightedMatches(_ counts: [String: Int], weight: Double, against target: Set<String>) -> Double {
            var total = 0.0
            for (term, count) in counts where target.contains(term) {
                total += weight * (1.0 + log(Double(count)))
            }
            return total
        }

        func recencyBoost(in text: String) -> Double {
            let ns = text as NSString
            let years = text.regexMatches("\\b(20\\d{2})\\b").compactMap { match -> Int? in
                Int(ns.substring(with: match.range))
            }
            guard let year = years.max() else { return 0 }
            if year >= currentYear { return 2.0 }
            if year == currentYear - 1 { return 1.2 }
            if year == currentYear - 2 { return 0.4 }
            return 0
        }

        func canonicalURL(_ raw: String) -> String {
            guard let components = URLComponents(string: raw) else { return raw.lowercased() }
            let host = components.host?.lowercased().replacingOccurrences(of: "www.", with: "") ?? ""
            var path = components.path.lowercased()
            while path.hasSuffix("/") { path.removeLast() }
            return host + path
        }

        func candidateDuplicate(_ lhs: SearchResult, _ rhs: SearchResult) -> Bool {
            let leftTitle = ResearchPlanner.tokenize(lhs.title)
            let rightTitle = ResearchPlanner.tokenize(rhs.title)
            let titleSimilarity = ResearchPlanner.jaccard(leftTitle, rightTitle)
            if titleSimilarity > 0.72 { return true }
            let leftSnippet = ResearchPlanner.tokenize(lhs.snippet)
            let rightSnippet = ResearchPlanner.tokenize(rhs.snippet)
            guard leftSnippet.count >= 6, rightSnippet.count >= 6 else { return false }
            let snippetSimilarity = ResearchPlanner.jaccard(leftSnippet, rightSnippet)
            return snippetSimilarity > 0.75 && titleSimilarity > 0.25
        }

        var seenURLs = Set<String>()
        var queryRanks: [Int: Int] = [:]
        var ranked: [RankedResult] = []
        for (queryIndex, result) in tagged {
            let rank = queryRanks[queryIndex, default: 0]
            queryRanks[queryIndex] = rank + 1
            let normalizedURL = canonicalURL(result.url)
            guard !normalizedURL.isEmpty, seenURLs.insert(normalizedURL).inserted else { continue }
            let titleCounts = ResearchPlanner.tokenCounts(result.title)
            let snippetCounts = ResearchPlanner.tokenCounts(result.snippet)
            let urlCounts = ResearchPlanner.tokenCounts(result.url)
            let titleScore = weightedMatches(titleCounts, weight: 1.8, against: terms)
            let snippetScore = weightedMatches(snippetCounts, weight: 1.0, against: terms)
            let urlScore = weightedMatches(urlCounts, weight: 0.5, against: terms)
            let rankBoost = max(0.0, 2.4 - Double(rank) * 0.35)
            let snippetBoost = result.snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.0 : 0.3
            let score = titleScore + snippetScore + urlScore + rankBoost + snippetBoost + recencyBoost(in: "\(result.title) \(result.snippet)")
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
            guard !selected.contains(where: {
                canonicalURL($0.result.url) == canonicalURL(item.result.url)
                    || candidateDuplicate($0.result, item.result)
            }) else { return }
            let itemDomain = domain(of: item)
            if enforceDomainDiversity, !itemDomain.isEmpty, seenDomains.contains(itemDomain) { return }
            selected.append(item)
            if !itemDomain.isEmpty { seenDomains.insert(itemDomain) }
        }

        // Make sure every planned query gets its best result represented.
        var coveredQueries = Set<Int>()
        for item in sorted where item.queryIndex >= 0 && coveredQueries.insert(item.queryIndex).inserted {
            add(item, enforceDomainDiversity: true)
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

/// Small in-memory cache shared across tool calls so follow-up questions and
/// repeated page fetches avoid redundant network work.
actor ResearchCache {
    static let shared = ResearchCache()

    private struct SearchEntry {
        let results: [SearchResult]
        let date: Date
    }

    private struct PageEntry {
        let page: FetchedPage
        let date: Date
        let maxChars: Int
    }

    private var searches: [String: SearchEntry] = [:]
    private var pages: [String: PageEntry] = [:]

    func searchResults(for query: String, maxResults: Int, now: Date = Date()) -> [SearchResult]? {
        let key = "\(query.lowercased())|\(maxResults)"
        guard let entry = searches[key], now.timeIntervalSince(entry.date) < 600 else { return nil }
        return entry.results
    }

    func storeSearch(_ results: [SearchResult], for query: String, maxResults: Int, now: Date = Date()) {
        let key = "\(query.lowercased())|\(maxResults)"
        searches[key] = SearchEntry(results: results, date: now)
    }

    func page(for url: String, maxChars: Int, now: Date = Date()) -> FetchedPage? {
        let key = url.lowercased()
        guard let entry = pages[key],
              entry.maxChars >= maxChars,
              now.timeIntervalSince(entry.date) < 21_600 else { return nil }
        return entry.page
    }

    func storePage(_ page: FetchedPage, for url: String, maxChars: Int, now: Date = Date()) {
        let key = url.lowercased()
        pages[key] = PageEntry(page: page, date: now, maxChars: maxChars)
    }
}
