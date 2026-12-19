import Foundation

enum MarkdownColumnAlignment: Equatable {
    case left
    case center
    case right
}

enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bulletList([String])
    case numberedList([String])
    case codeBlock(language: String?, code: String)
    case quote(String)
    case table(headers: [String], rows: [[String]], alignments: [MarkdownColumnAlignment])
    case divider
}

/// A small, dependency-free Markdown block parser tuned for model output:
/// headings, paragraphs, lists, blockquotes, fenced code, GFM tables and
/// horizontal rules. Inline emphasis, links and code are handled by
/// Foundation's AttributedString.
enum MarkdownParser {
    static func parse(_ markdown: String) -> [MarkdownBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        // Models sometimes stream a marker line that is still empty.
        if lines.last == "" { lines.removeLast() }

        var blocks: [MarkdownBlock] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }

            // Fenced code block
            if let fence = fenceInfo(trimmed) {
                let marker = fence.marker
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(marker) && candidate.trimmingCharacters(in: CharacterSet(charactersIn: "`~")).isEmpty {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                while codeLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    codeLines.removeLast()
                }
                let language = fence.language.isEmpty ? nil : fence.language
                blocks.append(.codeBlock(language: language, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Horizontal rule
            if isDivider(trimmed) {
                blocks.append(.divider)
                index += 1
                continue
            }

            // Heading
            if let heading = headingInfo(trimmed) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix(">") else { break }
                    var content = String(candidate.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    index += 1
                }
                blocks.append(.quote(quoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                continue
            }

            // GitHub-flavoured Markdown table
            if let table = tableInfo(in: lines, at: index) {
                blocks.append(.table(
                    headers: table.headers,
                    rows: table.rows,
                    alignments: table.alignments
                ))
                index = table.nextIndex
                continue
            }

            // Unordered list
            if bulletContent(trimmed) != nil {
                var items: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if let content = bulletContent(candidate) {
                        items.append(content)
                        index += 1
                    } else if !candidate.isEmpty, !startsBlock(candidate), let last = items.popLast() {
                        // Continuation line of the current item.
                        items.append(last + " " + candidate)
                        index += 1
                    } else {
                        break
                    }
                }
                blocks.append(.bulletList(items))
                continue
            }

            // Ordered list
            if numberedContent(trimmed) != nil {
                var items: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if let content = numberedContent(candidate) {
                        items.append(content)
                        index += 1
                    } else if !candidate.isEmpty, !startsBlock(candidate), let last = items.popLast() {
                        items.append(last + " " + candidate)
                        index += 1
                    } else {
                        break
                    }
                }
                blocks.append(.numberedList(items))
                continue
            }

            // Paragraph: collect until a blank line or another block starts.
            var paragraphLines: [String] = []
            while index < lines.count {
                let candidateRaw = lines[index]
                let candidate = candidateRaw.trimmingCharacters(in: .whitespaces)
                if candidate.isEmpty { break }
                if !paragraphLines.isEmpty && startsBlock(candidate) { break }
                if !paragraphLines.isEmpty && tableInfo(in: lines, at: index) != nil { break }
                paragraphLines.append(candidate)
                index += 1
            }
            if !paragraphLines.isEmpty {
                blocks.append(.paragraph(paragraphLines.joined(separator: "\n")))
            }
        }
        return blocks
    }

    // MARK: Line classifiers

    private static func startsBlock(_ trimmed: String) -> Bool {
        if fenceInfo(trimmed) != nil { return true }
        if isDivider(trimmed) { return true }
        if headingInfo(trimmed) != nil { return true }
        if trimmed.hasPrefix(">") { return true }
        if bulletContent(trimmed) != nil { return true }
        if numberedContent(trimmed) != nil { return true }
        return false
    }

    private static func fenceInfo(_ trimmed: String) -> (marker: String, language: String)? {
        if trimmed.hasPrefix("```") {
            let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            return ("```", language)
        }
        if trimmed.hasPrefix("~~~") {
            let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            return ("~~~", language)
        }
        return nil
    }

    private static func isDivider(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count == trimmed.replacingOccurrences(of: " ", with: "").count else { return false }
        if stripped.allSatisfy({ $0 == "-" }) && stripped.count >= 3 { return true }
        if stripped.allSatisfy({ $0 == "*" }) && stripped.count >= 3 { return true }
        if stripped.allSatisfy({ $0 == "_" }) && stripped.count >= 3 { return true }
        return false
    }

    private static func headingInfo(_ trimmed: String) -> (level: Int, text: String)? {
        guard trimmed.hasPrefix("#") else { return nil }
        var level = 0
        for character in trimmed {
            if character == "#" && level < 7 { level += 1 } else { break }
        }
        guard level >= 1, level <= 6 else { return nil }
        let remainder = String(trimmed.dropFirst(level))
        guard remainder.hasPrefix(" ") || remainder.hasPrefix("\t") else { return nil }
        let text = remainder.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (level, text)
    }

    private static func bulletContent(_ trimmed: String) -> String? {
        for prefix in ["- ", "* ", "+ ", "• "] {
            if trimmed.hasPrefix(prefix) {
                return String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    // MARK: Tables

    private struct ParsedTable {
        let headers: [String]
        let rows: [[String]]
        let alignments: [MarkdownColumnAlignment]
        let nextIndex: Int
    }

    private static func tableInfo(in lines: [String], at index: Int) -> ParsedTable? {
        guard index + 1 < lines.count else { return nil }
        guard let headers = tableCells(lines[index]), !headers.isEmpty else { return nil }
        guard let alignments = tableDelimiterAlignments(lines[index + 1]) else { return nil }

        var normalizedAlignments = alignments
        while normalizedAlignments.count < headers.count {
            normalizedAlignments.append(.left)
        }
        if normalizedAlignments.count > headers.count {
            normalizedAlignments = Array(normalizedAlignments.prefix(headers.count))
        }

        var rows: [[String]] = []
        var cursor = index + 2
        while cursor < lines.count {
            let raw = lines[cursor].trimmingCharacters(in: .whitespaces)
            if raw.isEmpty { break }
            guard let cells = tableCells(raw) else { break }
            var row = cells
            if row.count < headers.count {
                row.append(contentsOf: repeatElement("", count: headers.count - row.count))
            } else if row.count > headers.count {
                row = Array(row.prefix(headers.count))
            }
            rows.append(row)
            cursor += 1
        }
        return ParsedTable(
            headers: headers,
            rows: rows,
            alignments: normalizedAlignments,
            nextIndex: cursor
        )
    }

    private static func tableDelimiterAlignments(_ line: String) -> [MarkdownColumnAlignment]? {
        guard let cells = tableCells(line), !cells.isEmpty else { return nil }
        var alignments: [MarkdownColumnAlignment] = []
        for cell in cells {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let left = trimmed.hasPrefix(":")
            let right = trimmed.hasSuffix(":")
            var dashes = trimmed
            if left { dashes.removeFirst() }
            if right, !dashes.isEmpty { dashes.removeLast() }
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            if left && right {
                alignments.append(.center)
            } else if right {
                alignments.append(.right)
            } else {
                alignments.append(.left)
            }
        }
        return alignments
    }

    private static func tableCells(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }
        var body = trimmed
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|"), !body.hasSuffix("\\|") { body.removeLast() }

        var cells: [String] = []
        var current = ""
        var escaped = false
        var inCode = false
        for character in body {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "`" {
                inCode.toggle()
                current.append(character)
            } else if !inCode && character == "\\" {
                escaped = true
            } else if !inCode && character == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func numberedContent(_ trimmed: String) -> String? {
        var digits = ""
        var cursor = trimmed.startIndex
        while cursor < trimmed.endIndex, trimmed[cursor].isNumber, digits.count < 4 {
            digits.append(trimmed[cursor])
            cursor = trimmed.index(after: cursor)
        }
        guard !digits.isEmpty, cursor < trimmed.endIndex else { return nil }
        let punctuation = trimmed[cursor]
        guard punctuation == "." || punctuation == ")" else { return nil }
        let afterPunctuation = trimmed.index(after: cursor)
        guard afterPunctuation < trimmed.endIndex else { return nil }
        let spacer = trimmed[afterPunctuation]
        guard spacer == " " || spacer == "\t" else { return nil }
        let remainder = String(trimmed[trimmed.index(after: afterPunctuation)...])
        return remainder.trimmingCharacters(in: .whitespaces)
    }
}
