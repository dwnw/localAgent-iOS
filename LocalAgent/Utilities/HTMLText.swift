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

// MARK: - HTML text helpers used by search result parsing

enum HTMLText {
    /// Decodes named and numeric HTML character references.
    static func decodeEntities(_ input: String) -> String {
        OpenCodeHTML.decodeEntities(input)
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

    /// Strips scripts, styles and tags from an HTML fragment while keeping
    /// readable paragraph and list breaks for search snippets.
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
}
