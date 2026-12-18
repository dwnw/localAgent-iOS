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
        text = text.removingRegex("<(script|style|noscript|svg|template|canvas|iframe|select|option)\\b[^>]*>.*?</\\1\\s*>")
        text = text.replacingRegex("<br\\s*/?>", with: "\n")
        text = text.replacingRegex("<li\\b[^>]*>", with: "\n• ")
        text = text.replacingRegex("</(p|div|li|h[1-6]|tr|section|article|header|footer|blockquote|pre|table|ul|ol|dl|dt|dd|figure|figcaption)\\s*>", with: "\n")
        text = text.replacingRegex("<(p|div|h[1-6]|tr|section|article|blockquote|pre|ul|ol|table)\\b[^>]*>", with: "\n")
        text = text.replacingRegex("</t[dh]\\s*>", with: "  ")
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

    /// Extracts the main readable text from a full HTML document.
    static func extractReadableText(from html: String, maxLength: Int = 8000) -> (title: String?, text: String) {
        let title = extractTitle(from: html)
        var cleaned = html
        cleaned = cleaned.removingRegex("<!--.*?-->")
        cleaned = cleaned.removingRegex("<(script|style|noscript|svg|template|canvas|iframe)\\b[^>]*>.*?</\\1\\s*>")

        let article = cleaned.firstRegexGroup("<article\\b[^>]*>(.*?)</article>")
        let main = cleaned.firstRegexGroup("<main\\b[^>]*>(.*?)</main>")
        let body = cleaned.firstRegexGroup("<body\\b[^>]*>(.*?)</body>")

        var text = ""
        if let article {
            text = stripTags(article)
        }
        if text.count < 700, let main {
            let mainText = stripTags(main)
            if mainText.count > text.count { text = mainText }
        }
        if text.count < 400 {
            let fallback = stripTags(body ?? cleaned)
            if fallback.count > text.count { text = fallback }
        }
        if text.isEmpty {
            text = "No readable text was found on this page."
        }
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
