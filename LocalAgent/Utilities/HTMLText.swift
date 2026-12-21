import Foundation

// MARK: - Regex helpers

extension String {
    func regexMatches(_ pattern: String, options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let range = NSRange(startIndex..<endIndex, in: self)
        return regex.matches(in: self, options: [], range: range)
    }

    func firstRegexGroup(_ pattern: String, group: Int = 1, options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]) -> String? {
        guard let match = regexMatches(pattern, options: options).first,
              match.numberOfRanges > group,
              let range = Range(match.range(at: group), in: self) else { return nil }
        return String(self[range])
    }

    func replacingRegex(_ pattern: String, with template: String, options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return self }
        let range = NSRange(startIndex..<endIndex, in: self)
        return regex.stringByReplacingMatches(in: self, options: [], range: range, withTemplate: template)
    }

    func removingRegex(_ pattern: String, options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]) -> String {
        replacingRegex(pattern, with: "", options: options)
    }

    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func truncated(to maxLength: Int, suffix: String = "…") -> String {
        guard maxLength > 0 else { return "" }
        guard count > maxLength else { return self }
        let end = index(startIndex, offsetBy: maxLength)
        return String(self[..<end]).trimmingCharacters(in: .whitespacesAndNewlines) + suffix
    }
}

// MARK: - HTML → readable text

enum HTMLText {
    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ensp": " ", "emsp": " ", "thinsp": " ", "zwnj": "", "zwj": "",
        "ndash": "–", "mdash": "—", "hellip": "…", "middot": "·", "bull": "•",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»",
        "copy": "©", "reg": "®", "trade": "™", "deg": "°", "plusmn": "±", "times": "×",
        "divide": "÷", "frac12": "½", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢",
        "sect": "§", "para": "¶", "dagger": "†", "permil": "‰", "larr": "←", "rarr": "→",
        "uarr": "↑", "darr": "↓", "harr": "↔", "check": "✓"
    ]

    /// Decodes named and numeric HTML character references.
    static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        let pattern = "&(#x[0-9A-Fa-f]+|#[0-9]+|[A-Za-z][A-Za-z0-9]+);"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return input }
        let fullRange = NSRange(input.startIndex..<input.endIndex, in: input)
        let matches = regex.matches(in: input, range: fullRange)
        guard !matches.isEmpty else { return input }

        var output = input
        for match in matches.reversed() {
            guard let range = Range(match.range, in: output) else { continue }
            let token = String(output[range])
            if let decoded = decodeEntityToken(token) {
                output.replaceSubrange(range, with: decoded)
            }
        }
        return output
    }

    private static func decodeEntityToken(_ token: String) -> String? {
        guard token.hasPrefix("&"), token.hasSuffix(";"), token.count > 3 else { return nil }
        let body = String(token.dropFirst().dropLast())
        if body.hasPrefix("#x") || body.hasPrefix("#X") {
            let hex = String(body.dropFirst(2))
            guard let value = UInt32(hex, radix: 16), let scalar = UnicodeScalar(value) else { return nil }
            return String(Character(scalar))
        }
        if body.hasPrefix("#") {
            let digits = String(body.dropFirst())
            guard let value = UInt32(digits), let scalar = UnicodeScalar(value) else { return nil }
            return String(Character(scalar))
        }
        return namedEntities[body.lowercased()]
    }

    /// Collapses runs of spaces/tabs, trims each line and reduces blank lines.
    static func normalizeWhitespace(_ input: String) -> String {
        let unified = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        var lines: [String] = []
        for rawLine in unified.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            line = line.replacingRegex("[\\t ]+", with: " ", options: [])
            line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if lines.last?.isEmpty == false {
                    lines.append("")
                }
            } else {
                lines.append(line)
            }
        }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Strips scripts, styles and tags from an HTML fragment, keeping readable
    /// paragraph and list breaks.
    static func stripTags(_ html: String) -> String {
        var text = html
        text = text.removingRegex("<!--.*?-->")
        text = text.removingRegex("<(script|style|noscript|svg|template|canvas|iframe|nav|footer|aside|form|button|dialog|select|option)\\b[^>]*>.*?</\\1\\s*>")
        text = text.replacingRegex("<br\\s*/?>", with: "\n")
        text = text.replacingRegex("<li\\b[^>]*>", with: "\n• ")
        text = text.replacingRegex("</(p|div|li|h[1-6]|tr|section|article|header|footer|blockquote|pre|table|ul|ol|dl|dt|dd|figure|figcaption)\\s*>", with: "\n")
        text = text.replacingRegex("<(p|div|h[1-6]|tr|section|article|blockquote|pre|ul|ol|table)\\b[^>]*>", with: "\n")
        text = text.replacingRegex("</t[dh]\\s*>", with: " | ")
        text = text.removingRegex("<[^>]+>")
        text = decodeEntities(text)
        return normalizeWhitespace(text)
    }

    static func extractTitle(from html: String) -> String? {
        if let title = html.firstRegexGroup("<title\\b[^>]*>(.*?)</title>"), !title.trimmed.isEmpty {
            let cleaned = normalizeWhitespace(decodeEntities(title.removingRegex("<[^>]+>")))
            if !cleaned.isEmpty { return cleaned }
        }
        let metaPatterns = [
            "<meta[^>]+property=[\"']og:title[\"'][^>]+content=[\"']([^\"']+)[\"'][^>]*>",
            "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+property=[\"']og:title[\"'][^>]*>",
            "<meta[^>]+name=[\"']twitter:title[\"'][^>]+content=[\"']([^\"']+)[\"'][^>]*>"
        ]
        for pattern in metaPatterns {
            if let value = html.firstRegexGroup(pattern), !value.trimmed.isEmpty {
                return normalizeWhitespace(decodeEntities(value))
            }
        }
        return nil
    }

    static func extractPublishedDate(from html: String) -> String? {
        let patterns = [
            "\"datePublished\"\\s*:\\s*\"([^\"]+)\"",
            "<meta[^>]+property=[\"']article:published_time[\"'][^>]+content=[\"']([^\"']+)[\"'][^>]*>",
            "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+property=[\"']article:published_time[\"'][^>]*>",
            "<meta[^>]+name=[\"'](?:date|pubdate|publish-date)[\"'][^>]+content=[\"']([^\"']+)[\"'][^>]*>",
            "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+name=[\"'](?:date|pubdate|publish-date)[\"'][^>]*>",
            "<time[^>]+datetime=[\"']([^\"']+)[\"'][^>]*>"
        ]
        for pattern in patterns {
            if let value = html.firstRegexGroup(pattern) {
                let cleaned = decodeEntities(value).trimmed
                guard !cleaned.isEmpty else { continue }
                let prefix = String(cleaned.prefix(10))
                if prefix.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil {
                    return prefix
                }
                return cleaned.truncated(to: 40)
            }
        }
        return nil
    }

    static func extractMetaDescription(from html: String) -> String? {
        let patterns = [
            "<meta[^>]+name=[\"']description[\"'][^>]+content=[\"']([^\"']+)[\"'][^>]*>",
            "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+name=[\"']description[\"'][^>]*>",
            "<meta[^>]+property=[\"']og:description[\"'][^>]+content=[\"']([^\"']+)[\"'][^>]*>",
            "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+property=[\"']og:description[\"'][^>]*>"
        ]
        for pattern in patterns {
            if let value = html.firstRegexGroup(pattern), !value.trimmed.isEmpty {
                let cleaned = normalizeWhitespace(decodeEntities(value.removingRegex("<[^>]+>")))
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return nil
    }

    private struct ContentCandidate {
        let html: String
        let text: String
        let bonus: Double
    }

    private static let boilerplateTags = "script|style|noscript|svg|template|canvas|iframe|nav|header|footer|aside|form|button|dialog|menu|select|option"

    private static func cleanedDocument(_ html: String) -> String {
        var cleaned = html
        cleaned = cleaned.removingRegex("<!--.*?-->")
        cleaned = cleaned.removingRegex("<head\\b[^>]*>.*?</head\\s*>")
        cleaned = cleaned.removingRegex("<(\(boilerplateTags))\\b[^>]*>.*?</\\1\\s*>")
        return cleaned
    }

    private static let specKeywords: [String] = [
        "display", "screen", "chip", "chipset", "processor", "cpu", "gpu",
        "camera", "lens", "battery", "charging", "memory", "ram", "storage",
        "dimensions", "weight", "build", "resolution", "refresh", "os",
        "price", "release", "status", "network", "5g", "wifi", "wlan",
        "bluetooth", "sim", "audio", "speaker", "video", "photo", "sensor",
        "colors", "models", "announced", "body", "platform", "features", "tests"
    ]

    private static func plainText(_ fragment: String) -> String {
        var text = fragment
        text = text.removingRegex("<sup\\b[^>]*>.*?</sup\\s*>")
        text = text.replacingRegex("<br\\s*/?>", with: " ")
        text = text.removingRegex("<[^>]+>")
        text = decodeEntities(text)
        return normalizeWhitespace(text)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func simpleTokens(_ text: String) -> Set<String> {
        var result = Set<String>()
        var current = ""
        for character in text.lowercased() {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                if current.count >= 2 { result.insert(current) }
                current = ""
            }
        }
        if current.count >= 2 { result.insert(current) }
        return result
    }

    private static func compactAlphanumeric(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func selectedProductIndices(productNames: [String], focusQuery: String) -> [Int] {
        let queryTokens = simpleTokens(focusQuery)
        let compactQuery = compactAlphanumeric(focusQuery)
        guard !queryTokens.isEmpty, !compactQuery.isEmpty else { return [] }

        struct Candidate {
            let index: Int
            let score: Double
            let tokenCount: Int
        }
        var candidates: [Candidate] = []
        for (index, name) in productNames.enumerated() {
            let tokens = simpleTokens(name)
            guard !tokens.isEmpty else { continue }
            let matched = tokens.filter { queryTokens.contains($0) }.count
            let allMatched = matched == tokens.count
            let compactName = compactAlphanumeric(name)
            let exactPhrase = compactName.count >= 4 && compactQuery.contains(compactName)
            let score = (allMatched ? 3.0 : (Double(matched) / Double(tokens.count)) * 1.5) + (exactPhrase ? 2.0 : 0)
            guard score >= 2.9 else { continue }
            candidates.append(Candidate(index: index, score: score, tokenCount: tokens.count))
        }
        candidates.sort {
            if abs($0.score - $1.score) > 0.001 { return $0.score > $1.score }
            if $0.tokenCount != $1.tokenCount { return $0.tokenCount > $1.tokenCount }
            return $0.index < $1.index
        }
        return candidates.prefix(2).map(\.index).sorted()
    }

    /// Extracts server-rendered product-comparison matrices (for example Apple's
    /// compare pages) where every feature row contains a cell for each product
    /// column. Only the product columns mentioned in the recent conversation or
    /// URL are kept, which avoids returning a 30-phone matrix.
    private static func structuredComparisonMarkdown(
        from html: String,
        title: String?,
        focusQuery: String
    ) -> String? {
        guard html.contains("data-type=\"products\""),
              html.contains("data-type=\"features\"") else { return nil }
        let rowMatches = html.regexMatches(#"<div[^>]*class="[^"]*\bbackport-row\b[^"]*"[^>]*>"#)
        guard rowMatches.count > 2 else { return nil }
        let ns = html as NSString
        var productNames: [String] = []
        var rows: [(label: String, values: [String])] = []

        let labelPattern = #"<div[^>]*data-type="features"[^>]*>\s*<div[^>]*data-store-value="[^"]*"[^>]*>(.*?)</div>"#
        let cellPattern = #"<div[^>]*class="[^"]*\bcell-item\b[^"]*"[^>]*>\s*<div[^>]*data-store-value="[^"]*"[^>]*>(.*?)</div>"#
        let productPattern = #"<div[^>]*data-type="products"[^>]*>\s*<div[^>]*data-store-value="[^"]*"[^>]*>(.*?)</div>"#

        for (index, match) in rowMatches.enumerated() {
            let start = match.range.upperBound
            let end = index + 1 < rowMatches.count ? rowMatches[index + 1].range.location : ns.length
            guard end > start else { continue }
            let fragment = ns.substring(with: NSRange(location: start, length: end - start))
            if productNames.isEmpty, fragment.contains("data-type=\"products\"") {
                productNames = fragment.regexMatches(productPattern).compactMap { item in
                    guard item.numberOfRanges > 1,
                          let range = Range(item.range(at: 1), in: fragment) else { return nil }
                    let name = plainText(String(fragment[range]))
                    return name.isEmpty ? nil : name
                }
                continue
            }
            guard !productNames.isEmpty,
                  let rawLabel = fragment.firstRegexGroup(labelPattern) else { continue }
            let label = plainText(rawLabel)
            guard !label.isEmpty else { continue }
            let cellMatches = fragment.regexMatches(cellPattern)
            guard cellMatches.count == productNames.count else { continue }
            let values = cellMatches.map { item -> String in
                guard item.numberOfRanges > 1,
                      let range = Range(item.range(at: 1), in: fragment) else { return "" }
                return plainText(String(fragment[range]))
            }
            rows.append((label: label, values: values))
        }

        let selected = selectedProductIndices(productNames: productNames, focusQuery: focusQuery)
        guard !selected.isEmpty, !rows.isEmpty else { return nil }

        func escapeCell(_ value: String) -> String {
            value.replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var lines: [String] = [
            "## \(title ?? "Comparison")",
            "",
            "| Feature | " + selected.map { escapeCell(productNames[$0]) }.joined(separator: " | ") + " |",
            "| --- |" + selected.map { _ in " --- |" }.joined()
        ]
        var seenRows = Set<String>()
        for row in rows {
            let label = escapeCell(row.label)
            guard !label.isEmpty, !label.lowercased().contains("dynamic-price") else { continue }
            let values = selected.map { row.values[$0] }
            let meaningful = values.filter { !$0.isEmpty && $0 != "-" && $0 != "—" }
            guard !meaningful.isEmpty else { continue }
            let displayValues = values.map { value -> String in
                let cleaned = escapeCell(value)
                return cleaned.isEmpty || cleaned == "-" ? "—" : cleaned
            }
            let joinedValues = displayValues.joined(separator: " | ")
            guard !joinedValues.contains("{$"), !joinedValues.contains("$price."),
                  !joinedValues.contains("Available at authorized resellers") else { continue }
            let key = "\(label)|\(joinedValues)"
            guard seenRows.insert(key).inserted else { continue }
            lines.append("| \(label) | \(joinedValues) |")
        }
        guard lines.count > 4 else { return nil }
        return lines.joined(separator: "\n")
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        guard line.contains("-"), line.contains("|") else { return false }
        return line.allSatisfy { $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " }
    }

    private static func parseTableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func specWeight(_ term: String) -> Double {
        switch term {
        case "display", "screen", "chip", "chipset", "processor", "cpu", "gpu",
             "camera", "lens", "battery", "charging", "memory", "ram", "storage",
             "dimensions", "weight", "build", "resolution", "refresh", "os", "price":
            return 1.0
        case "video", "photo", "sensor", "body", "platform", "features", "sim",
             "audio", "speaker", "models", "announced", "release", "status", "colors":
            return 0.45
        case "network", "5g", "wifi", "wlan", "bluetooth", "tests":
            return 0.15
        default:
            return 0.3
        }
    }

    private static func specScore(_ lowercasedText: String) -> Double {
        specKeywords.reduce(0) { total, term in
            total + (lowercasedText.contains(term) ? specWeight(term) : 0)
        }
    }

    private static func tableRowScore(
        label: String,
        values: [String],
        rowText: String,
        focusTerms: Set<String>
    ) -> Double {
        let lower = rowText.lowercased()
        let focusHits = focusTerms.filter { lower.contains($0) }.count
        let spec = min(3.0, specScore(lower))
        let hasNumber = lower.contains(where: { $0.isNumber })
        let sameValues = values.count >= 2 && Set(values.map { $0.lowercased() }).count == 1
        var score = 0.7
            + Double(focusHits) * 2.5
            + spec
            + (hasNumber ? 0.35 : 0)
            + (sameValues ? -0.2 : 0.4)
        if label.isEmpty { score *= 0.45 }
        if values.isEmpty { score = 0.2 }
        let length = rowText.count
        if length > 420 {
            score *= 0.08
        } else if length > 260 {
            score *= 0.25
        } else if length > 160 {
            score *= 0.6
        }
        return score
    }

    private static func compactTableBlock(
        _ block: String,
        maxCharacters: Int,
        focusTerms: Set<String>
    ) -> String {
        let lines = block.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2, lines.allSatisfy({ $0.hasPrefix("|") }) else {
            return truncateForAgent(block, maxLength: maxCharacters)
        }
        let separatorIndex = lines.firstIndex(where: isTableSeparator) ?? min(1, lines.count - 1)
        let prefixLines = Array(lines.prefix(separatorIndex + 1))
        let base = prefixLines.joined(separator: "\n")
        var remaining = maxCharacters - base.count - 2
        guard remaining > 0 else { return base }

        let dataStart = separatorIndex + 1
        guard dataStart < lines.count else { return base }
        var currentSection: Int?
        var rowScores: [(index: Int, score: Double, section: Int?)] = []
        for index in dataStart..<lines.count {
            let cells = parseTableCells(lines[index])
            let nonEmpty = cells.filter { !$0.isEmpty }
            if nonEmpty.count <= 1 {
                if !nonEmpty.isEmpty { currentSection = index }
                continue
            }
            let label = cells.first ?? ""
            let values = Array(cells.dropFirst()).filter { !$0.isEmpty }
            let score = tableRowScore(
                label: label,
                values: values,
                rowText: lines[index],
                focusTerms: focusTerms
            )
            rowScores.append((index: index, score: score, section: currentSection))
        }
        guard !rowScores.isEmpty else { return base }

        var included = Set<Int>()
        for row in rowScores.sorted(by: { $0.score > $1.score }) {
            var cost = lines[row.index].count + 1
            let needsSection: Int?
            if let section = row.section, !included.contains(section) {
                needsSection = section
                cost += lines[section].count + 1
            } else {
                needsSection = nil
            }
            guard cost <= remaining else { continue }
            included.insert(row.index)
            if let section = needsSection { included.insert(section) }
            remaining -= cost
            if remaining < 60 { break }
        }
        guard !included.isEmpty else { return base }

        var resultLines = prefixLines
        for index in dataStart..<lines.count where included.contains(index) {
            resultLines.append(lines[index])
        }
        return resultLines.joined(separator: "\n")
    }

    private struct MarkdownBlock {
        let text: String
        let isTable: Bool
        let isHeading: Bool
        let score: Double
        let nearestHeadingIndex: Int?
    }

    private static func isLinkHeavyBlock(_ block: String) -> Bool {
        if block.contains("|") { return false }
        let lines = block.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if !lines.isEmpty, lines.allSatisfy({ line in
            line.hasPrefix("http://") || line.hasPrefix("https://")
                || line.hasPrefix("- http://") || line.hasPrefix("- https://")
        }) {
            return true
        }
        let links = block.regexMatches(#"\[[^\]]*\]\([^)]+\)"#)
        guard !links.isEmpty else { return false }
        let ns = block as NSString
        let linkChars = links.reduce(0) { total, match in
            total + ns.substring(with: match.range).count
        }
        if Double(linkChars) >= Double(block.count) * 0.45 { return true }
        return !lines.isEmpty && lines.allSatisfy { line in
            line.hasPrefix("- [") || line.hasPrefix("* [") || line.hasPrefix("[")
        }
    }

    private static func blockScore(
        _ block: String,
        focusTerms: Set<String>
    ) -> Double {
        let lower = block.lowercased()
        let focusHits = focusTerms.filter { lower.contains($0) }.count
        let spec = min(4.0, specScore(lower))
        if block.hasPrefix("#") {
            return 2.0 + Double(focusHits) * 1.5 + min(0.8, spec * 0.2)
        }
        if block.contains("| ---") || block.hasPrefix("|") {
            let lines = block.split(separator: "\n").map(String.init)
            let rowCount = max(1, lines.filter { $0.hasPrefix("|") }.count - 1)
            let averageLength = Double(block.count) / Double(rowCount)
            var score = 1.2
                + Double(focusHits) * 1.8
                + spec
                + min(1.0, Double(rowCount) * 0.03)
            if averageLength > 320 {
                score *= 0.35
            } else if averageLength > 200 {
                score *= 0.65
            } else if averageLength > 120 {
                score *= 0.85
            }
            return score
        }
        let hasNumber = lower.contains(where: { $0.isNumber })
        var score = Double(focusHits) * 1.8
            + min(1.5, spec * 0.35)
            + min(1.5, Double(block.count) / 400.0)
            + (hasNumber ? 0.2 : 0)
        if block.count < 40 { score *= 0.6 }
        return score
    }

    /// Keeps the most useful sections and table rows so a long page fits the
    /// model's context instead of blindly cutting off after the first N chars.
    private static func fitMarkdown(
        _ markdown: String,
        maxLength: Int,
        focusQuery: String
    ) -> String {
        let limit = max(300, maxLength)
        let focusTerms = simpleTokens(focusQuery)
        let rawBlocks = markdown.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !isLinkHeavyBlock($0) }
        guard !rawBlocks.isEmpty else {
            return truncateForAgent(markdown, maxLength: limit)
        }

        var blocks: [MarkdownBlock] = []
        var currentHeading: Int?
        for raw in rawBlocks {
            let isHeading = raw.hasPrefix("#")
            let isTable = raw.contains("| ---") || raw.hasPrefix("|")
            let score = blockScore(raw, focusTerms: focusTerms)
            let heading = isHeading ? nil : currentHeading
            blocks.append(MarkdownBlock(
                text: raw,
                isTable: isTable,
                isHeading: isHeading,
                score: score,
                nearestHeadingIndex: heading
            ))
            if isHeading {
                currentHeading = blocks.count - 1
            }
        }

        func joinedSelection(_ selection: [Int: String]) -> String {
            var pieces: [String] = []
            for index in blocks.indices {
                guard let text = selection[index] else { continue }
                if blocks[index].isHeading {
                    let hasContentAfter = selection.keys.contains { other in
                        other > index && !blocks[other].isHeading
                    }
                    if !hasContentAfter { continue }
                }
                pieces.append(text)
            }
            return pieces.joined(separator: "\n\n")
        }

        if blocks.reduce(0, { $0 + $1.text.count + 2 }) <= limit {
            let all = Dictionary(uniqueKeysWithValues: blocks.indices.map { ($0, blocks[$0].text) })
            return joinedSelection(all)
        }

        let order = blocks.indices.sorted { blocks[$0].score > blocks[$1].score }
        var selected: [Int: String] = [:]
        var remaining = limit - 90
        for index in order {
            guard selected[index] == nil, remaining > 40 else { continue }
            let block = blocks[index]
            if block.isTable && block.text.count > remaining {
                guard remaining > 320 else { continue }
                let compact = compactTableBlock(
                    block.text,
                    maxCharacters: remaining,
                    focusTerms: focusTerms
                )
                if !compact.isEmpty, compact.count <= remaining + 40 {
                    selected[index] = compact
                    remaining -= compact.count + 2
                }
                continue
            }
            var cost = block.text.count + 2
            var headingToAdd: Int?
            if let heading = block.nearestHeadingIndex,
               selected[heading] == nil,
               heading != index {
                headingToAdd = heading
                cost += blocks[heading].text.count + 2
            }
            guard cost <= remaining else {
                if !block.isHeading, remaining > 240 {
                    selected[index] = truncateForAgent(block.text, maxLength: max(160, remaining - 50))
                    remaining = 0
                }
                continue
            }
            selected[index] = block.text
            if let heading = headingToAdd {
                selected[heading] = blocks[heading].text
            }
            remaining -= cost
        }

        guard !selected.isEmpty else {
            return truncateForAgent(markdown, maxLength: limit)
        }
        var omitted = false
        for index in blocks.indices {
            guard let text = selected[index] else {
                omitted = true
                continue
            }
            if text != blocks[index].text { omitted = true }
            if blocks[index].isHeading {
                let hasContentAfter = selected.keys.contains { other in
                    other > index && !blocks[other].isHeading
                }
                if !hasContentAfter { omitted = true }
            }
        }
        var result = joinedSelection(selected)
        if omitted {
            result += "\n\n[Content trimmed to the most relevant sections to fit context]"
        }
        if result.count > limit + 80 {
            result = truncateForAgent(result, maxLength: limit)
        }
        return result
    }

    private static func contentScore(_ candidate: ContentCandidate) -> Double {
        let fragmentNS = candidate.html as NSString
        let linkChars = candidate.html.regexMatches("<a\\b[^>]*>.*?</a>").reduce(0) { total, match in
            let anchor = fragmentNS.substring(with: match.range)
            return total + stripTags(anchor).count
        }
        let density = Double(linkChars) / Double(max(1, candidate.text.count))
        let penalty = min(0.75, density * 1.1)
        let lines = candidate.text.split(separator: "\n").count
        let base = Double(candidate.text.count) * (1.0 - penalty) + Double(lines) * 25.0
        return max(0, base * candidate.bonus)
    }

    private static func bestContentHTML(from cleaned: String) -> String? {
        let ns = cleaned as NSString
        var candidates: [ContentCandidate] = []
        for match in cleaned.regexMatches("<article\\b[^>]*>.*?</article>") {
            let fragment = ns.substring(with: match.range)
            let text = stripTags(fragment)
            if !text.isEmpty { candidates.append(ContentCandidate(html: fragment, text: text, bonus: 1.25)) }
        }
        if let main = cleaned.firstRegexGroup("<main\\b[^>]*>(.*?)</main>") {
            let text = stripTags(main)
            if !text.isEmpty { candidates.append(ContentCandidate(html: main, text: text, bonus: 1.20)) }
        }
        if let body = cleaned.firstRegexGroup("<body\\b[^>]*>(.*?)</body>") {
            let text = stripTags(body)
            if !text.isEmpty { candidates.append(ContentCandidate(html: body, text: text, bonus: 1.0)) }
        } else {
            let text = stripTags(cleaned)
            if !text.isEmpty { candidates.append(ContentCandidate(html: cleaned, text: text, bonus: 0.9)) }
        }
        return candidates.max { contentScore($0) < contentScore($1) }?.html
    }

    /// Extracts the main readable text from a full HTML document. Scores every
    /// `<article>` and `<main>` candidate (not just the first one) and penalizes
    /// link-heavy blocks, so teaser cards and navigation menus do not crowd out
    /// the actual article.
    static func extractReadableText(
        from html: String,
        maxLength: Int = 8000,
        focusQuery: String = ""
    ) -> (title: String?, text: String) {
        let title = extractTitle(from: html)
        if let comparison = structuredComparisonMarkdown(from: html, title: title, focusQuery: focusQuery) {
            return (title, fitMarkdown(comparison, maxLength: maxLength, focusQuery: focusQuery))
        }
        let cleaned = cleanedDocument(html)
        let contentHTML = bestContentHTML(from: cleaned) ?? cleaned
        var text = stripTags(contentHTML)

        if text.count < 250, let description = extractMetaDescription(from: html) {
            if description.count > text.count {
                text = description
            } else if !text.isEmpty {
                text = description + "\n\n" + text
            }
        }
        let tables = extractTables(from: cleaned)
        if !tables.isEmpty {
            let normalizedText = normalizeWhitespace(text)
            let tableProbe = String(tables.prefix(160))
            let visiblePrefix = String(normalizedText.prefix(max(0, maxLength)))
            if !visiblePrefix.contains(tableProbe) {
                text = tables + "\n\n" + text
            }
        }
        if text.isEmpty {
            text = "No readable text was found on this page."
        }
        return (title, truncateForAgent(text, maxLength: maxLength))
    }

    /// Extracts readable table content so specification/value tables survive
    /// readability scoring and page truncation.
    static func extractTables(from html: String) -> String {
        let matches = html.regexMatches("<table\\b[^>]*>.*?</table>")
        guard !matches.isEmpty else { return "" }
        let ns = html as NSString
        var rows: [String] = []
        var seen = Set<String>()
        for match in matches {
            let fragment = ns.substring(with: match.range)
            let text = stripTags(fragment)
            guard text.count >= 16 else { continue }
            for line in text.components(separatedBy: "\n") {
                let row = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard row.count >= 8, seen.insert(row.lowercased()).inserted else { continue }
                rows.append(row)
            }
        }
        return rows.joined(separator: "\n")
    }

    private static func replacingMatches(
        in text: String,
        pattern: String,
        transform: ([String]) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return text
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var output = text
        for match in matches.reversed() {
            var groups: [String] = []
            for index in 0..<match.numberOfRanges {
                let range = match.range(at: index)
                groups.append(range.location == NSNotFound ? "" : ns.substring(with: range))
            }
            guard let range = Range(match.range, in: output) else { continue }
            output.replaceSubrange(range, with: transform(groups))
        }
        return output
    }

    private static func markdownInline(_ fragment: String) -> String {
        let text = decodeEntities(fragment.removingRegex("<[^>]+>"))
        return normalizeWhitespace(text).replacingOccurrences(of: "\n", with: " ")
    }

    private static func markdownTable(from fragment: String) -> String? {
        let rowMatches = fragment.regexMatches("<tr\\b[^>]*>(.*?)</tr\\s*>")
        let fragmentNS = fragment as NSString
        var rows: [[String]] = []
        for rowMatch in rowMatches where rowMatch.numberOfRanges >= 2 {
            let rowHTML = fragmentNS.substring(with: rowMatch.range(at: 1))
            let rowNS = rowHTML as NSString
            let cellMatches = rowHTML.regexMatches("<t[dh]\\b[^>]*>(.*?)</t[dh]\\s*>")
            let cells = cellMatches.compactMap { cellMatch -> String? in
                guard cellMatch.numberOfRanges >= 2 else { return nil }
                let cellHTML = rowNS.substring(with: cellMatch.range(at: 1))
                return markdownInline(cellHTML).replacingOccurrences(of: "|", with: "\\|")
            }
            if !cells.isEmpty { rows.append(cells) }
        }
        guard let header = rows.first, !header.isEmpty else { return nil }
        let columnCount = rows.map(\.count).max() ?? header.count
        func padded(_ row: [String]) -> [String] {
            row + Array(repeating: "", count: max(0, columnCount - row.count))
        }
        var lines = [
            "| " + padded(header).joined(separator: " | ") + " |",
            "| " + Array(repeating: "---", count: columnCount).joined(separator: " | ") + " |"
        ]
        for row in rows.dropFirst() {
            lines.append("| " + padded(row).joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    /// Converts HTML into readable Markdown for the `webfetch` tool's default
    /// markdown format, preserving headings, links, lists and tables.
    static func extractMarkdown(
        from html: String,
        maxLength: Int = 8000,
        focusQuery: String = ""
    ) -> (title: String?, text: String) {
        let title = extractTitle(from: html)
        if let comparison = structuredComparisonMarkdown(from: html, title: title, focusQuery: focusQuery) {
            return (title, fitMarkdown(comparison, maxLength: maxLength, focusQuery: focusQuery))
        }
        let cleaned = cleanedDocument(html)
        let contentHTML = bestContentHTML(from: cleaned) ?? cleaned
        var markdown = contentHTML
        markdown = replacingMatches(in: markdown, pattern: "<table\\b[^>]*>.*?</table\\s*>") { groups in
            guard let table = markdownTable(from: groups[0]) else { return "\n\n" }
            return "\n\n\(table)\n\n"
        }
        markdown = replacingMatches(in: markdown, pattern: "<pre\\b[^>]*>(.*?)</pre\\s*>") { groups in
            let code = decodeEntities(groups[1].removingRegex("<[^>]+>")).trimmed
            return "\n\n```\n\(code)\n```\n\n"
        }
        markdown = replacingMatches(in: markdown, pattern: "<a\\b[^>]*\\bhref\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a\\s*>") { groups in
            let href = decodeEntities(groups[1]).trimmed
            let label = markdownInline(groups[2])
            guard !href.isEmpty else { return label }
            return label.isEmpty ? href : "[\(label)](\(href))"
        }
        for level in 1...6 {
            markdown = replacingMatches(in: markdown, pattern: "<h\(level)\\b[^>]*>(.*?)</h\(level)\\s*>") { groups in
                let heading = markdownInline(groups[1])
                guard !heading.isEmpty else { return "" }
                return "\n\n\(String(repeating: "#", count: level)) \(heading)\n\n"
            }
        }
        markdown = replacingMatches(in: markdown, pattern: "<(strong|b)\\b[^>]*>(.*?)</\\1\\s*>") { groups in
            "**\(markdownInline(groups[2]))**"
        }
        markdown = replacingMatches(in: markdown, pattern: "<(em|i)\\b[^>]*>(.*?)</\\1\\s*>") { groups in
            "*\(markdownInline(groups[2]))*"
        }
        markdown = replacingMatches(in: markdown, pattern: "<code\\b[^>]*>(.*?)</code\\s*>") { groups in
            "`\(markdownInline(groups[1]))`"
        }
        markdown = replacingMatches(in: markdown, pattern: "<img\\b[^>]*>") { groups in
            let tag = groups[0]
            let alt = tag.firstRegexGroup("\\balt\\s*=\\s*[\"']([^\"']*)[\"']") ?? ""
            let src = tag.firstRegexGroup("\\bsrc\\s*=\\s*[\"']([^\"']+)[\"']") ?? ""
            guard !src.isEmpty else { return "" }
            return "![\(decodeEntities(alt).trimmed)](\(decodeEntities(src).trimmed))"
        }
        markdown = markdown.replacingRegex("<li\\b[^>]*>", with: "\n- ")
        markdown = markdown.replacingRegex("</li\\s*>", with: "")
        markdown = markdown.replacingRegex("<br\\s*/?>", with: "\n")
        markdown = markdown.replacingRegex("<hr\\s*/?>", with: "\n\n---\n\n")
        markdown = markdown.replacingRegex("<blockquote\\b[^>]*>", with: "\n> ")
        markdown = markdown.replacingRegex("</(p|div|section|article|header|main|ul|ol|blockquote|tr|figure|figcaption)\\s*>", with: "\n\n")
        markdown = markdown.replacingRegex("<[^>]+>", with: "")
        markdown = decodeEntities(markdown)
        let normalized = normalizeWhitespace(markdown)
        let text = normalized.isEmpty
            ? extractReadableText(from: html, maxLength: maxLength, focusQuery: focusQuery).text
            : fitMarkdown(normalized, maxLength: maxLength, focusQuery: focusQuery)
        return (title, text)
    }

    static func truncateForAgent(_ text: String, maxLength: Int) -> String {
        let limit = max(200, maxLength)
        guard text.count > limit else { return text }
        let hardEnd = text.index(text.startIndex, offsetBy: limit)
        var cut = hardEnd
        // Prefer to trim at a paragraph or sentence boundary in the last 20%.
        let searchStart = text.index(text.startIndex, offsetBy: Int(Double(limit) * 0.8))
        if let newline = text[searchStart..<hardEnd].lastIndex(of: "\n") {
            cut = newline
        } else if let period = text[searchStart..<hardEnd].lastIndex(of: ".") {
            cut = text.index(after: period)
        } else if let space = text[searchStart..<hardEnd].lastIndex(of: " ") {
            cut = space
        }
        let prefix = String(text[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix + "\n\n[Content truncated at \(limit) characters]"
    }
}
