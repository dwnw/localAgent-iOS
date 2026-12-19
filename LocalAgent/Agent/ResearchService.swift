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
        let aspects: [String]
        let requestedAspects: [String]
        let isComparison: Bool
        let directURL: String?
    }

    static let comparisonAspects: [String] = [
        "specs", "specifications", "review", "reviews", "camera", "battery",
        "performance", "chip", "display", "screen", "design", "price", "cost",
        "software", "updates", "pros", "cons", "rating", "benchmark", "comparison"
    ]

    private static let aspectLexicon: [(name: String, keywords: [String])] = [
        ("camera", ["camera", "photo", "photography", "video", "zoom", "lens", "portrait"]),
        ("battery", ["battery", "charging", "endurance", "charge", "power"]),
        ("performance", ["performance", "chip", "processor", "benchmark", "speed", "gaming", "game", "cpu", "gpu"]),
        ("display", ["display", "screen", "oled", "refresh", "brightness", "resolution"]),
        ("price", ["price", "cost", "value", "expensive", "cheap", "worth", "budget", "under"]),
        ("software", ["software", "ios", "android", "updates", "support", "features"]),
        ("design", ["design", "build", "durability", "weight", "size", "materials", "colors", "colour"]),
        ("audio", ["audio", "speaker", "sound", "microphone"]),
        ("review", ["review", "reviews", "rating", "pros", "cons", "opinion", "opinions"]),
        ("specs", [
            "spec", "specs", "specification", "specifications", "spec sheet",
            "raw specs", "dimensions", "weight", "chipset", "ram", "storage",
            "mah", "milliamp", "milliamp-hours", "battery capacity"
        ])
    ]

    static let defaultComparisonAspects = ["camera", "battery", "performance", "display", "price", "review"]

    static func plan(query: String, now: Date = Date()) -> Plan {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let year = String(Calendar(identifier: .gregorian).component(.year, from: now))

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
            guard !left.isEmpty, !right.isEmpty else {
                return searchPlan(query: trimmed, year: year)
            }
            let entities = [left, right]
            let requestedAspects = extractAspects(from: trimmed)
            var aspects = requestedAspects
            if aspects.isEmpty { aspects = defaultComparisonAspects }
            let aspectWords = aspects.filter { $0 != "review" }.prefix(2).joined(separator: " ")
            let aspectSuffix = aspectWords.isEmpty ? "" : " \(aspectWords)"
            let lowerTrimmed = trimmed.lowercased()
            let wantsRawSpecs = requestedAspects.contains("specs") ||
                lowerTrimmed.contains("raw spec") ||
                lowerTrimmed.contains("milliamp") ||
                lowerTrimmed.contains("mah") ||
                lowerTrimmed.contains("specification")
            var searches: [String]
            if wantsRawSpecs {
                searches = [
                    "\(left) official specifications battery mAh display size chipset \(year)",
                    "\(right) official specifications battery mAh display size chipset \(year)",
                    "\(left) vs \(right) full specifications comparison table \(year)",
                    "\(left) \(right) specs battery capacity mAh"
                ]
            } else {
                searches = [
                    "\(left) specs review \(year)",
                    "\(right) specs review \(year)",
                    "\(left) vs \(right) comparison review\(aspectSuffix) \(year)",
                    "\(left) \(right) pros and cons review \(year)"
                ]
            }
            searches = deduplicateSearches(searches)
            return Plan(
                originalQuery: trimmed,
                searches: searches,
                entities: entities,
                aspects: aspects,
                requestedAspects: requestedAspects,
                isComparison: true,
                directURL: nil
            )
        }

        return searchPlan(query: trimmed, year: year)
    }

    private static func searchPlan(query: String, year: String) -> Plan {
        let lower = query.lowercased()
        let aspects = extractAspects(from: query)
        var searches = [query]
        if aspects.contains("specs") {
            searches.append("\(query) official specifications")
            searches.append("\(query) battery mAh display size chipset specs \(year)")
        } else {
            if !lower.contains(year) {
                searches.append("\(query) \(year)")
            }
            if !aspects.isEmpty {
                searches.append("\(query) \(aspects.prefix(2).joined(separator: " "))")
            } else if !lower.contains("review") && !lower.contains("facts") {
                searches.append("\(query) facts explanation")
            }
        }
        return Plan(
            originalQuery: query,
            searches: deduplicateSearches(searches),
            entities: [],
            aspects: aspects,
            requestedAspects: aspects,
            isComparison: false,
            directURL: nil
        )
    }

    static func extractAspects(from query: String) -> [String] {
        let lower = query.lowercased()
        return aspectLexicon.compactMap { entry in
            entry.keywords.contains(where: { lower.contains($0) }) ? entry.name : nil
        }
    }

    static func aspectTerms(_ aspect: String) -> Set<String> {
        var terms: Set<String> = [aspect]
        if let entry = aspectLexicon.first(where: { $0.name == aspect }) {
            terms.formUnion(entry.keywords)
            terms.formUnion(tokenize(entry.keywords.joined(separator: " ")))
        }
        if aspect == "specs" {
            terms.formUnion([
                "mah", "milliamp", "mp", "megapixel", "gb", "tb", "inch",
                "inches", "hz", "nits", "ppi", "resolution", "refresh",
                "display", "screen", "battery", "camera", "processor",
                "cores", "charging", "weight", "dimensions", "chipset",
                "ram", "storage"
            ])
        }
        return terms
    }

    static func quantitativePattern(for aspect: String) -> String? {
        switch aspect {
        case "specs":
            return "\\d[\\d.,]*\\s*(?:mah|milliamp(?:[- ]hours?)?|mp|gb|tb|inch(?:es)?|hz|nits|mm|w|wh|ppi|ghz|mb|%|hours?|hrs?)|\\d{3,4}\\s*[x×]\\s*\\d{3,4}|f/\\d(?:\\.\\d+)?"
        case "battery":
            return "\\d[\\d.,]*\\s*(?:mah|milliamp(?:[- ]hours?)?|wh|w|hours?|hrs?|minutes?|%)"
        case "camera":
            return "\\d[\\d.,]*\\s*(?:mp|megapixels?|mm|fps|x\\s*zoom|k)|f/\\d(?:\\.\\d+)?"
        case "display":
            return "\\d[\\d.,]*\\s*(?:inch(?:es)?|hz|nits|ppi|mm)|\\d{3,4}\\s*[x×]\\s*\\d{3,4}"
        case "price":
            return "(?:\\$|€|£)\\s?\\d|\\d[\\d.,]*\\s*(?:dollars|usd|eur|gbp)"
        case "performance":
            return "\\d[\\d.,]*\\s*(?:gb|ghz|mhz|cores?)|\\d{3,}"
        default:
            return nil
        }
    }

    static func hasQuantitativeEvidence(for aspect: String, in text: String) -> Bool {
        guard let pattern = quantitativePattern(for: aspect) else { return true }
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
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
        // Drop trailing sentences/clauses so instructions like "Give me a
        // verdict" or "- based on reviews" don't become part of an entity.
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cut = value.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?\n")) {
            value = String(value[..<cut.lowerBound])
        }
        let clauseMarkers = [" using ", " based on ", " according to ", " with reviews ", " to give ", " and give "]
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
        let trailingNoise: Set<String> = [
            "review", "reviews", "comparison", "compare", "specs",
            "specifications", "camera", "cameras", "battery", "performance",
            "display", "screen", "price", "pros", "cons", "verdict",
            "sources", "short", "recent", "using"
        ]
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

    /// Looks at initial search titles to turn vague references like "Samsung's
    /// latest flagship" into concrete model names (for example "Galaxy S26 Ultra")
    /// and produces a small follow-up search set.
    static func refinedEntities(
        plan: Plan,
        tagged: [(queryIndex: Int, result: SearchResult)]
    ) -> [String] {
        guard plan.isComparison else { return plan.entities }
        let allResults = tagged.map(\.result)
        var resolved: [String] = []
        for (index, entity) in plan.entities.enumerated() {
            let pool = tagged.filter { $0.queryIndex == index }.map(\.result)
            let candidates = pool.isEmpty ? allResults : pool
            if let candidate = refinedEntity(from: candidates, entity: entity) {
                resolved.append(candidate)
            } else {
                resolved.append(entity)
            }
        }
        return resolved
    }

    static func refinementQueries(
        plan: Plan,
        tagged: [(queryIndex: Int, result: SearchResult)],
        year: String
    ) -> [String] {
        guard plan.isComparison else { return [] }
        let resolved = refinedEntities(plan: plan, tagged: tagged)
        let refined = zip(plan.entities, resolved).compactMap { original, name -> String? in
            name.lowercased() != original.lowercased() ? name : nil
        }
        var queries: [String] = []
        var seen = Set(plan.searches.map { $0.lowercased() })
        for name in refined {
            let query = "\(name) specs review \(year)"
            if seen.insert(query.lowercased()).inserted {
                queries.append(query)
            }
        }
        if resolved.count == 2, !refined.isEmpty {
            let aspectWords = plan.aspects.filter { $0 != "review" }.prefix(2).joined(separator: " ")
            let aspectSuffix = aspectWords.isEmpty ? "" : " \(aspectWords)"
            let query = "\(resolved[0]) vs \(resolved[1]) comparison review\(aspectSuffix) \(year)"
            if seen.insert(query.lowercased()).inserted {
                queries.append(query)
            }
        }
        return Array(queries.prefix(3))
    }

    static func missingRequestedAspects(
        plan: Plan,
        highlights: [ResearchHighlight],
        sources: [ResearchSource]
    ) -> [String] {
        guard !plan.requestedAspects.isEmpty else { return [] }
        return plan.requestedAspects.filter { aspect in
            let terms = aspectTerms(aspect)
            var passages = highlights.filter { $0.aspect == aspect }.map(\.text)
            for source in sources {
                for passage in source.passages {
                    let tokens = tokenize(passage)
                    if !tokens.intersection(terms).isEmpty {
                        passages.append(passage)
                    }
                }
            }
            if passages.isEmpty { return true }
            if let pattern = quantitativePattern(for: aspect) {
                return !passages.contains {
                    $0.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
                }
            }
            return false
        }
    }

    static func searchSuffix(for aspect: String) -> String {
        switch aspect {
        case "specs":
            return "full specifications battery mAh display size chipset ram"
        case "battery":
            return "battery capacity mAh"
        case "camera":
            return "camera megapixels zoom specs"
        case "display":
            return "display size resolution refresh rate nits"
        case "price":
            return "price cost"
        case "performance":
            return "chipset ram benchmark specs"
        default:
            return "\(aspect) specs review"
        }
    }

    static func missingEntities(plan: Plan, sources: [ResearchSource]) -> [String] {
        guard plan.isComparison else { return [] }
        let text = sources.flatMap { [$0.title, $0.url] + $0.passages }.joined(separator: " ")
        let tokens = tokenize(text)
        return plan.entities.filter { entity in
            let distinctive = entityTokens(entity)
            return !distinctive.isEmpty && distinctive.intersection(tokens).isEmpty
        }
    }

    static func gapQueries(
        plan: Plan,
        entities: [String],
        missingAspects: [String],
        missingEntities: [String],
        year: String,
        existingSearches: [String]
    ) -> [String] {
        var queries: [String] = []
        let pair: String? = plan.isComparison && entities.count >= 2
            ? "\(entities[0]) vs \(entities[1])"
            : entities.first
        for aspect in missingAspects.prefix(2) {
            let suffix = searchSuffix(for: aspect)
            if let pair {
                queries.append("\(pair) \(suffix) \(year)")
            } else {
                queries.append("\(plan.originalQuery) \(suffix) \(year)")
            }
        }
        for entity in missingEntities.prefix(2) {
            queries.append("\(entity) official specifications battery mAh display chipset \(year)")
        }
        var seen = Set(existingSearches.map { $0.lowercased() })
        var result: [String] = []
        for query in queries {
            let key = query.lowercased()
            if seen.insert(key).inserted {
                result.append(query)
            }
        }
        return Array(result.prefix(3))
    }

    private static func refinedEntity(from results: [SearchResult], entity: String) -> String? {
        let distinctive = entityTokens(entity)
        let tokens = distinctive.isEmpty ? tokenize(entity) : distinctive
        guard !tokens.isEmpty else { return nil }
        let noise: Set<String> = [
            "review", "reviews", "specs", "specifications", "tested", "test",
            "hands", "comparison", "versus", "vs", "deal", "deals", "price",
            "release", "date", "first", "look", "explained", "verdict", "pros",
            "cons", "why", "best"
        ]
        for result in results {
            let combined = "\(result.title) \(result.snippet)".lowercased()
            guard tokens.contains(where: { combined.contains($0) }) else { continue }
            var head = result.title
            for separator in [" | ", " - ", " – ", " — ", ":"] {
                if let range = head.range(of: separator) {
                    head = String(head[..<range.lowerBound])
                }
            }
            var words = head.split(separator: " ").map {
                String($0).trimmingCharacters(in: .punctuationCharacters)
            }.filter { !$0.isEmpty }
            guard let start = words.firstIndex(where: {
                tokens.contains($0.lowercased())
            }) else { continue }
            words = Array(words[start...])
            while words.count > 1, let last = words.last, noise.contains(last.lowercased()) {
                words.removeLast()
            }
            if words.count > 6 { words = Array(words.prefix(6)) }
            let candidate = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { continue }
            if candidate.lowercased() == entity.lowercased() { return nil }
            // Only accept a refinement that adds specificity (for example a
            // model number or an extra product word), not just a shorter brand.
            let entityLower = entity.lowercased()
            let candidateWords = candidate.lowercased().split(separator: " ").map(String.init)
            let addsSpecificity = candidateWords.contains { word in
                !entityLower.contains(word)
            }
            guard addsSpecificity else { return nil }
            return candidate
        }
        return nil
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
        let aspects: Set<String>
    }

    /// Splits extracted page text into compact passages and scores them against
    /// the original question, entities and requested aspects. Selection prefers
    /// passages that add new aspects instead of repeating the same point.
    static func selectPassages(
        from text: String,
        plan: ResearchPlanner.Plan,
        maxPassages: Int = 3
    ) -> [String] {
        let candidates = passages(from: text)
        guard !candidates.isEmpty else { return [] }
        let terms = ResearchPlanner.keyTerms(for: plan)
        var aspectSet = Set(ResearchPlanner.comparisonAspects)
        aspectSet.formUnion(plan.aspects)
        let entityTokens = plan.entities.map { ResearchPlanner.entityTokens($0) }.filter { !$0.isEmpty }
        let entityTermUnion = entityTokens.reduce(into: Set<String>()) { $0.formUnion($1) }
        let queryTerms = terms.subtracting(aspectSet).subtracting(entityTermUnion)

        let scored: [ScoredPassage] = candidates.enumerated().map { index, passage in
            let tokens = ResearchPlanner.tokenize(passage)
            let queryHits = Double(tokens.intersection(queryTerms).count)
            let aspectHits = tokens.intersection(aspectSet)
            let entityMatches = Double(entityTokens.filter { !$0.intersection(tokens).isEmpty }.count)
            let hasNumber = passage.range(of: "\\d", options: .regularExpression) != nil
            let numberBonus = hasNumber && (plan.aspects.contains("price") || plan.aspects.contains("performance") || plan.isComparison) ? 0.6 : 0.0
            let positionBonus = index == 0 ? 0.5 : max(0, 0.2 - Double(index) * 0.02)
            let score = queryHits * 1.2 + Double(aspectHits.count) * 1.5 +
                entityMatches * 4.0 + numberBonus + positionBonus
            return ScoredPassage(index: index, text: passage, score: score, aspects: aspectHits)
        }

        let ranked = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }

        var chosen: [ScoredPassage] = []
        let hasRelevant = ranked.first.map { $0.score > 0.5 } ?? false
        let pool = hasRelevant
            ? ranked
            : scored.map { ScoredPassage(index: $0.index, text: $0.text, score: 0.0, aspects: $0.aspects) }

        while chosen.count < maxPassages {
            var coveredAspects = Set<String>()
            for item in chosen { coveredAspects.formUnion(item.aspects) }
            var best: ScoredPassage?
            var bestScore = -Double.infinity
            for item in pool {
                if chosen.contains(where: { $0.index == item.index }) { continue }
                if chosen.contains(where: { ResearchPlanner.jaccard(
                    ResearchPlanner.tokenize($0.text),
                    ResearchPlanner.tokenize(item.text)
                ) > 0.75 }) { continue }
                guard item.text.count >= minimumPassageLength || chosen.isEmpty else { continue }
                let newAspects = Double(item.aspects.subtracting(coveredAspects).count)
                let effectiveScore = item.score + newAspects * 1.25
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
                ScoredPassage(index: $0.offset, text: $0.element, score: 0, aspects: [])
            }
            chosen = Array(fallback)
        }
        return chosen.sorted { $0.index < $1.index }.map(\.text)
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
}

/// Compact, model-readable view of the agent state after each research round.
struct ResearchObservation: Sendable {
    let question: String
    let round: Int
    let today: String
    let entities: [String]
    let requestedAspects: [String]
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
        let startedAt = Date()
        let deadline = startedAt.addingTimeInterval(24)
        let safeBudget = max(1200, evidenceBudgetCharacters)
        let plan = ResearchPlanner.plan(query: query, now: now)
        let currentYear = Calendar(identifier: .gregorian).component(.year, from: now)
        let yearString = String(currentYear)
        let maxTotalSources = min(max(maxSources, 2), compact ? 3 : 6)
        var allSearches = plan.searches
        var resolvedEntities = plan.entities
        var trace: [ResearchTraceEvent] = []

        func record(_ phase: String, _ detail: String) {
            trace.append(ResearchTraceEvent(timestamp: Date(), phase: phase, detail: detail))
        }

        record("plan", plan.directURL != nil
            ? "Direct URL fetch: \(plan.directURL ?? "")"
            : "Planned \(plan.searches.count) queries: \(plan.searches.joined(separator: " | "))")

        var roundSelected: [RankedResult]
        var latestSearchResults: [SearchResult] = []
        if let directURL = plan.directURL {
            onProgress("Reading page…")
            let host = URL(string: directURL)?.host ?? directURL
            roundSelected = [
                RankedResult(
                    result: SearchResult(title: host, url: directURL, snippet: ""),
                    queryIndex: 0,
                    score: 1
                )
            ]
        } else {
            var initialQueries: [String] = []
            var initialURLs: [String] = []
            var plannerProvidedInitialPlan = false

            if let planner {
                let observation = makeObservation(
                    question: plan.originalQuery,
                    round: 0,
                    today: now,
                    entities: plan.entities,
                    plan: plan,
                    missingAspects: [],
                    missingEntities: [],
                    searches: [],
                    sources: [],
                    searchResults: []
                )
                onProgress("Planning research…")
                if let step = await planner(observation) {
                    let thought = step.thought.trimmingCharacters(in: .whitespacesAndNewlines)
                    let queries = step.searchQueries
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let urls = step.fetchURLs.compactMap { URLSafety.normalizedPublicURL(from: $0)?.absoluteString }
                    record(
                        "model-plan",
                        "Initial plan | Thought: \(thought.isEmpty ? "(none)" : thought) | searches: \(queries.isEmpty ? "none" : queries.joined(separator: " | ")) | fetch: \(urls.isEmpty ? "none" : urls.joined(separator: " | ")) | done: \(step.done)"
                    )
                    if !queries.isEmpty || !urls.isEmpty {
                        plannerProvidedInitialPlan = true
                        initialQueries = Array(queries.prefix(4))
                        initialURLs = Array(urls.prefix(2))
                    } else if step.done {
                        record("agent-finish", "Planner decided no web research is needed.")
                        throw ResearchError.notNeeded
                    }
                }
            }

            if !plannerProvidedInitialPlan {
                initialQueries = plan.searches
                record(
                    "fallback-plan",
                    planner == nil
                        ? "No model planner available; using deterministic queries: \(plan.searches.joined(separator: " | "))"
                        : "Planner returned no actions; using deterministic queries: \(plan.searches.joined(separator: " | "))"
                )
            }

            onProgress(initialQueries.isEmpty ? "Fetching planned pages…" : "Searching \(initialQueries.count) queries…")
            let initialTagged = initialQueries.isEmpty ? [] : await searchAll(queries: initialQueries)
            allSearches = initialQueries
            var tagged = initialTagged
            latestSearchResults = initialTagged.map(\.result)
            if !initialTagged.isEmpty {
                record("search", "\(initialTagged.count) results for \(initialQueries.count) queries")
            }
            resolvedEntities = ResearchPlanner.refinedEntities(plan: plan, tagged: initialTagged)

            if !plannerProvidedInitialPlan, !initialTagged.isEmpty {
                let extraQueries = ResearchPlanner.refinementQueries(
                    plan: plan,
                    tagged: initialTagged,
                    year: yearString
                )
                if !extraQueries.isEmpty && Date() < deadline {
                    onProgress("Resolving product names…")
                    let extraTagged = await searchAll(queries: extraQueries)
                    let offset = initialQueries.count
                    for item in extraTagged {
                        tagged.append((queryIndex: offset + item.queryIndex, result: item.result))
                    }
                    allSearches.append(contentsOf: extraQueries)
                    latestSearchResults = tagged.map(\.result)
                    record("refine", "Resolved \(resolvedEntities.joined(separator: " / ")) with \(extraQueries.count) follow-up queries")
                } else if !extraQueries.isEmpty {
                    record("budget", "Skipped entity-refinement searches due to time budget")
                }
            }

            var initialSelected: [RankedResult] = []
            if !tagged.isEmpty {
                initialSelected = selectSources(
                    from: tagged,
                    plan: plan,
                    limit: maxTotalSources,
                    currentYear: currentYear
                )
            }
            for (index, urlString) in initialURLs.enumerated() where initialSelected.count < maxTotalSources {
                guard let url = URL(string: urlString) else { continue }
                let host = url.host?.replacingOccurrences(of: "www.", with: "") ?? urlString
                initialSelected.append(RankedResult(
                    result: SearchResult(title: host, url: urlString, snippet: ""),
                    queryIndex: 10_000 + index,
                    score: 100
                ))
            }

            if initialSelected.isEmpty && plannerProvidedInitialPlan && !plan.searches.isEmpty {
                record("fallback-plan", "Planner actions produced no usable sources; trying deterministic fallback queries")
                let fallbackTagged = await searchAll(queries: plan.searches)
                allSearches.append(contentsOf: plan.searches)
                latestSearchResults = fallbackTagged.map(\.result)
                initialSelected = selectSources(
                    from: fallbackTagged,
                    plan: plan,
                    limit: maxTotalSources,
                    currentYear: currentYear
                )
            }

            if plannerProvidedInitialPlan {
                record("agent-step", "Initial planner actions produced \(initialSelected.count) sources")
            }
            guard !initialSelected.isEmpty else { throw ResearchError.noResults }
            roundSelected = initialSelected
        }

        let sourceBudget = max(600, Int(Double(safeBudget) * 0.7))
        let perSourceBudget = max(180, sourceBudget / max(1, maxTotalSources))
        let maxPassages = max(1, min(compact ? 2 : 3, perSourceBudget / 230))
        let passageCharLimit = max(140, min(450, perSourceBudget / max(1, maxPassages)))
        let highlightAspectCount = min(plan.aspects.count, compact ? 3 : 5)
        let highlightCharLimit = max(
            120,
            min(380, max(1, Int(Double(safeBudget) * 0.3) / max(1, highlightAspectCount * 2)))
        )
        var sources: [ResearchSource] = []
        var contentSignatures: [Set<String>] = []
        var highlights: [ResearchHighlight] = []
        var round = 0

        while true {
            onProgress("Reading \(roundSelected.count) pages…")
            let fetched = await fetchAll(roundSelected)
            onProgress("Selecting evidence…")
            let existingURLs = Set(sources.map { $0.url.lowercased() })

            for (index, item) in roundSelected.enumerated() {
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
                        plan: plan,
                        maxPassages: maxPassages
                    ).map { $0.truncated(to: passageCharLimit) }
                } else {
                    title = item.result.title
                    urlString = item.result.url
                    if existingURLs.contains(urlString.lowercased()) || sources.contains(where: { $0.url.lowercased() == urlString.lowercased() }) {
                        continue
                    }
                    domain = URL(string: item.result.url)?.host?.replacingOccurrences(of: "www.", with: "") ?? ""
                    published = nil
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
                    published: published,
                    passages: passages
                ))
            }

            if sources.isEmpty {
                throw ResearchError.noReadableSources
            }
            highlights = buildHighlights(
                sources: sources,
                plan: plan,
                compact: compact,
                maxChars: highlightCharLimit
            )
            record("round", "Round \(round + 1): \(sources.count) sources, \(highlights.count) highlights")

            let missingAspects = ResearchPlanner.missingRequestedAspects(
                plan: plan,
                highlights: highlights,
                sources: sources
            )
            let missingEntities = ResearchPlanner.missingEntities(plan: plan, sources: sources)
            let hasGaps = !missingAspects.isEmpty || !missingEntities.isEmpty

            if hasGaps {
                record(
                    "coverage",
                    "Missing aspects: \(missingAspects.isEmpty ? "none" : missingAspects.joined(separator: ", ")); missing entities: \(missingEntities.isEmpty ? "none" : missingEntities.joined(separator: ", "))"
                )
            } else if !plan.requestedAspects.isEmpty {
                onProgress("Coverage check passed")
                record("coverage", "All requested aspects covered: \(plan.requestedAspects.joined(separator: ", "))")
            } else {
                record("coverage", "No explicit aspect gaps detected")
            }

            if round >= 2 || plan.directURL != nil {
                break
            }
            guard Date() < deadline else {
                record("budget", "Time budget reached before next research step")
                break
            }

            var plannerQueries: [String] = []
            var plannerURLs: [String] = []
            var plannerResponded = false
            if let planner {
                let observation = makeObservation(
                    question: plan.originalQuery,
                    round: round + 1,
                    today: now,
                    entities: resolvedEntities,
                    plan: plan,
                    missingAspects: [],
                    missingEntities: [],
                    searches: allSearches,
                    sources: sources,
                    searchResults: latestSearchResults
                )
                onProgress("Planning next research step…")
                if let step = await planner(observation) {
                    let thought = step.thought.trimmingCharacters(in: .whitespacesAndNewlines)
                    let actionQueries = step.searchQueries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    let actionURLs = step.fetchURLs.compactMap { URLSafety.normalizedPublicURL(from: $0)?.absoluteString }
                    record(
                        "model-plan",
                        "Thought: \(thought.isEmpty ? "(none)" : thought) | searches: \(actionQueries.isEmpty ? "none" : actionQueries.joined(separator: " | ")) | fetch: \(actionURLs.isEmpty ? "none" : actionURLs.joined(separator: " | ")) | done: \(step.done)"
                    )
                    var seenQueries = Set(allSearches.map { $0.lowercased() })
                    plannerQueries = actionQueries.filter { seenQueries.insert($0.lowercased()).inserted }
                    let knownURLs = Set(sources.map { $0.url.lowercased() })
                    plannerURLs = actionURLs.filter { !knownURLs.contains($0.lowercased()) }
                    plannerQueries = Array(plannerQueries.prefix(3))
                    plannerURLs = Array(plannerURLs.prefix(2))
                    if step.done && plannerQueries.isEmpty && plannerURLs.isEmpty {
                        record("agent-finish", "Planner decided the evidence is sufficient.")
                        break
                    }
                    plannerResponded = !plannerQueries.isEmpty || !plannerURLs.isEmpty
                }
            }

            let gapQueries: [String]
            if plannerResponded {
                gapQueries = []
            } else if hasGaps {
                gapQueries = ResearchPlanner.gapQueries(
                    plan: plan,
                    entities: resolvedEntities,
                    missingAspects: missingAspects,
                    missingEntities: missingEntities,
                    year: yearString,
                    existingSearches: allSearches
                )
            } else {
                gapQueries = []
            }
            var nextQueries = plannerResponded ? plannerQueries : gapQueries
            nextQueries = Array(nextQueries.prefix(4))

            if nextQueries.isEmpty && plannerURLs.isEmpty {
                if hasGaps {
                    record("agent-finish", "No further follow-up queries available for remaining gaps.")
                }
                break
            }
            onProgress(plannerQueries.isEmpty && plannerURLs.isEmpty ? "Filling evidence gaps…" : "Running planned follow-up research…")
            let nextTagged = nextQueries.isEmpty ? [] : await searchAll(queries: nextQueries)
            if !nextQueries.isEmpty { allSearches.append(contentsOf: nextQueries) }
            if !nextTagged.isEmpty {
                latestSearchResults = nextTagged.map(\.result)
            }

            let remainingBudget = max(0, maxTotalSources + 2 - sources.count)
            let nextLimit = min(3, remainingBudget)
            guard nextLimit > 0 else { break }
            let knownURLs = Set(sources.map { $0.url.lowercased() })
            var extraSelected = selectSources(
                from: nextTagged,
                plan: plan,
                limit: nextLimit,
                currentYear: currentYear
            ).filter { !knownURLs.contains($0.result.url.lowercased()) }
            for (index, urlString) in plannerURLs.enumerated() where extraSelected.count < nextLimit {
                guard let url = URL(string: urlString) else { continue }
                let host = url.host?.replacingOccurrences(of: "www.", with: "") ?? urlString
                extraSelected.append(RankedResult(
                    result: SearchResult(title: host, url: urlString, snippet: ""),
                    queryIndex: 10_000 + index,
                    score: 100
                ))
            }

            let stepLabel = plannerQueries.isEmpty && plannerURLs.isEmpty ? "gap-search" : "agent-step"
            record(
                stepLabel,
                "\(nextQueries.count) queries, \(plannerURLs.count) direct URLs produced \(extraSelected.count) new sources"
            )
            guard !extraSelected.isEmpty else { break }
            roundSelected = extraSelected
            round += 1
        }

        let evidenceCharacters = sources.reduce(0) { total, source in
            total + source.passages.reduce(0) { $0 + $1.count }
        }
        record("evidence", "Selected \(sources.count) sources, \(highlights.count) highlights, \(evidenceCharacters) chars")
        return ResearchResult(
            query: plan.originalQuery,
            entities: resolvedEntities,
            searches: allSearches,
            aspects: plan.aspects,
            requestedAspects: plan.requestedAspects,
            highlights: highlights,
            sources: sources,
            evidenceCharacters: evidenceCharacters,
            trace: trace
        )
    }

    private func makeObservation(
        question: String,
        round: Int,
        today: Date,
        entities: [String],
        plan: ResearchPlanner.Plan,
        missingAspects: [String],
        missingEntities: [String],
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
            if let excerpt = source.passages.first, !excerpt.isEmpty {
                line += "\n  \(excerpt.truncated(to: 240))"
            }
            return line
        }
        var seenURLs = Set<String>()
        var resultSummaries: [String] = []
        for result in searchResults where seenURLs.insert(result.url.lowercased()).inserted {
            if resultSummaries.count >= 10 { break }
            resultSummaries.append("\(result.title) — \(result.url) — \(result.snippet.truncated(to: 220))")
        }
        return ResearchObservation(
            question: question,
            round: round,
            today: formatter.string(from: today),
            entities: entities,
            requestedAspects: plan.requestedAspects,
            missingAspects: missingAspects,
            missingEntities: missingEntities,
            searches: searches,
            sourceSummaries: sourceSummaries,
            resultSummaries: resultSummaries
        )
    }

    private func buildHighlights(
        sources: [ResearchSource],
        plan: ResearchPlanner.Plan,
        compact: Bool,
        maxChars: Int
    ) -> [ResearchHighlight] {
        let requested = plan.requestedAspects
        let ordered = requested + plan.aspects.filter { !requested.contains($0) }
        let aspects = Array(ordered.prefix(compact ? 3 : 5))
        guard !aspects.isEmpty else { return [] }
        let entityTerms = plan.entities.reduce(into: Set<String>()) {
            $0.formUnion(ResearchPlanner.entityTokens($1))
        }
        var highlights: [ResearchHighlight] = []

        for aspect in aspects {
            let terms = ResearchPlanner.aspectTerms(aspect)
            var candidates: [(source: ResearchSource, text: String, score: Double)] = []
            for source in sources {
                for passage in source.passages {
                    let tokens = ResearchPlanner.tokenize(passage)
                    let aspectHits = tokens.intersection(terms).count
                    guard aspectHits > 0 else { continue }
                    let entityHits = tokens.intersection(entityTerms).count
                    let quantitativeBonus = ResearchPlanner.hasQuantitativeEvidence(for: aspect, in: passage) ? 5.0 : 0.0
                    let score = Double(aspectHits) * 1.5 + Double(entityHits) * 1.2 + quantitativeBonus
                    candidates.append((source, passage, score))
                }
            }
            candidates.sort { $0.score > $1.score }
            var usedSources = Set<Int>()
            for candidate in candidates {
                guard usedSources.count < 2 else { break }
                guard usedSources.insert(candidate.source.number).inserted else { continue }
                highlights.append(ResearchHighlight(
                    aspect: aspect,
                    sourceNumber: candidate.source.number,
                    text: candidate.text.truncated(to: min(compact ? 300 : 380, maxChars))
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
        plan: ResearchPlanner.Plan,
        limit: Int,
        currentYear: Int
    ) -> [RankedResult] {
        let terms = ResearchPlanner.keyTerms(for: plan)
        var aspects = Set(ResearchPlanner.comparisonAspects)
        aspects.formUnion(plan.aspects)
        let wantsRawSpecs = plan.requestedAspects.contains("specs")
        if wantsRawSpecs {
            aspects.formUnion([
                "mah", "milliamp", "battery", "capacity", "display", "screen",
                "resolution", "refresh", "chipset", "processor", "ram", "storage",
                "camera", "megapixel", "weight", "dimensions", "charging", "nits",
                "hz", "ppi", "inch", "inches"
            ])
        }

        func matchesEntity(_ text: String, _ tokens: Set<String>, _ entity: String) -> Bool {
            let target = ResearchPlanner.entityTokens(entity)
            if !target.isEmpty {
                return !target.intersection(tokens).isEmpty
            }
            return text.lowercased().contains(entity.lowercased())
        }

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

        let preferredDomains: Set<String> = [
            "theverge.com", "engadget.com", "cnet.com", "tomsguide.com",
            "techradar.com", "gsmarena.com", "notebookcheck.net", "rtings.com",
            "wired.com", "arstechnica.com", "reuters.com", "bbc.com", "bbc.co.uk",
            "nytimes.com", "theguardian.com", "wikipedia.org", "apple.com", "samsung.com"
        ]
        let specDomains: Set<String> = [
            "gsmarena.com", "phonearena.com", "notebookcheck.net", "kimovil.com",
            "nanoreview.net", "versus.com", "devicespecifications.com",
            "apple.com", "samsung.com", "google.com"
        ]

        var seenURLs = Set<String>()
        var ranked: [RankedResult] = []
        for (queryIndex, result) in tagged {
            let normalizedURL = canonicalURL(result.url)
            guard !normalizedURL.isEmpty, seenURLs.insert(normalizedURL).inserted else { continue }
            let host = URL(string: result.url)?.host?.lowercased().replacingOccurrences(of: "www.", with: "") ?? ""
            let text = "\(result.title) \(result.snippet) \(result.url)"
            let tokens = ResearchPlanner.tokenize(text)
            let titleCounts = ResearchPlanner.tokenCounts(result.title)
            let snippetCounts = ResearchPlanner.tokenCounts(result.snippet)
            let urlCounts = ResearchPlanner.tokenCounts(result.url)
            let titleScore = weightedMatches(titleCounts, weight: 1.8, against: terms)
            let snippetScore = weightedMatches(snippetCounts, weight: 1.0, against: terms)
            let urlScore = weightedMatches(urlCounts, weight: 0.5, against: terms)
            let aspectScore = weightedMatches(titleCounts, weight: 1.5, against: aspects) +
                weightedMatches(snippetCounts, weight: 0.8, against: aspects)
            let entityMatches = Double(plan.entities.filter {
                !$0.isEmpty && matchesEntity(text, tokens, $0)
            }.count)
            let domainBoost = preferredDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) ? 1.5 : 0.0
            let specDomainBoost = wantsRawSpecs && specDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) ? 2.0 : 0.0
            let snippetBoost = result.snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.0 : 0.5
            let lowerTitle = result.title.lowercased()
            var intentBoost = 0.0
            if lowerTitle.contains("review") || lowerTitle.contains("hands-on") || lowerTitle.contains("tested") {
                intentBoost += wantsRawSpecs ? 0.2 : 0.8
            }
            if lowerTitle.contains("specs") || lowerTitle.contains("specifications") || lowerTitle.contains("spec sheet") {
                intentBoost += wantsRawSpecs ? 1.4 : 0.4
            }
            if lowerTitle.contains(" vs ") || lowerTitle.contains("comparison") {
                intentBoost += 0.4
            }
            let lowerSnippet = result.snippet.lowercased()
            if wantsRawSpecs {
                let specTerms = ["mah", "display", "chipset", "ram", "storage", "camera", "inch", "hz", "nits", "weight"]
                intentBoost += Double(specTerms.filter { lowerSnippet.contains($0) }.count) * 0.3
            }
            let score = titleScore + snippetScore + urlScore + aspectScore +
                entityMatches * 4.0 + domainBoost + specDomainBoost + snippetBoost + intentBoost +
                recencyBoost(in: text)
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
