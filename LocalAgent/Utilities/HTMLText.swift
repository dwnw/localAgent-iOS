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

    private static func cleanedDocument(_ html: String) -> String {
        var cleaned = html
        cleaned = cleaned.removingRegex("<!--.*?-->")
        cleaned = cleaned.removingRegex("<head\\b[^>]*>.*?</head\\s*>")
        cleaned = cleaned.removingRegex("<(script|style|noscript|svg|template|canvas|iframe|nav|footer|aside|form|button|dialog|select|option)\\b[^>]*>.*?</\\1\\s*>")
        return cleaned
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
    static func extractReadableText(from html: String, maxLength: Int = 8000) -> (title: String?, text: String) {
        let title = extractTitle(from: html)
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
    static func extractMarkdown(from html: String, maxLength: Int = 8000) -> (title: String?, text: String) {
        let title = extractTitle(from: html)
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
        let text = normalized.isEmpty ? extractReadableText(from: html, maxLength: maxLength).text : normalized
        return (title, truncateForAgent(text, maxLength: maxLength))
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
