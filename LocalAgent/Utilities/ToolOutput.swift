import Foundation

/// Direct Swift port of opencode's `packages/core/src/tool-output.ts`.
enum ToolOutputTruncator {
    static let maxLines = 2_000
    static let maxBytes = 50 * 1024
    static let retentionSeconds: TimeInterval = 7 * 24 * 60 * 60
    static let directoryName = "tool-output"

    struct Result {
        let text: String
        let truncated: Bool
        let outputPath: String?
    }

    private struct Ends {
        let start: [UInt8]
        let end: [UInt8]
        let endCutsLine: Bool
        let cut: Int
    }

    static func truncate(
        _ text: String,
        maxLines: Int = ToolOutputTruncator.maxLines,
        maxBytes: Int = ToolOutputTruncator.maxBytes
    ) -> Result {
        let bytes = Array(text.utf8)
        let totalLines = countLines(text)
        if totalLines <= maxLines, bytes.count <= maxBytes {
            return Result(text: text, truncated: false, outputPath: nil)
        }
        let saved = writeFullOutput(text)
        let ends = keepEnds(
            head: bytes,
            tail: bytes,
            tailFrom: 0,
            size: bytes.count,
            maxBytes: maxBytes,
            maxLines: maxLines
        )
        var parts: [String] = []
        let startText = String(decoding: ends.start, as: UTF8.self)
        let endText = String(decoding: ends.end, as: UTF8.self)
        var note = cutNote(ends, total: totalLines, saved: saved.display)
        if !startText.isEmpty { parts.append(stripTrailingNewline(startText)) }
        if !note.isEmpty { parts.append(stripTrailingNewline(note)) }
        if !endText.isEmpty { parts.append(stripTrailingNewline(endText)) }
        note = parts.joined(separator: "\n\n")
        return Result(text: note, truncated: true, outputPath: saved.path)
    }

    private static func stripTrailingNewline(_ text: String) -> String {
        guard text.unicodeScalars.last == "\n" else { return text }
        var result = text
        result.removeLast()
        return result
    }

    private static func writeFullOutput(_ text: String) -> (display: String, path: String?) {
        let fileManager = FileManager.default
        let base = ModelStorage.applicationSupportDirectory.appendingPathComponent(directoryName, isDirectory: true)
        let file = base.appendingPathComponent("tool_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)))
        do {
            try fileManager.createDirectory(at: base, withIntermediateDirectories: true)
            cleanupOldOutputs(in: base, fileManager: fileManager)
            try Data(text.utf8).write(to: file, options: .atomic)
            return ("full output saved to \(file.path)", file.path)
        } catch {
            return ("full output could not be saved: \(error.localizedDescription)", nil)
        }
    }

    /// Removes retained outputs older than opencode's 7-day retention window.
    private static func cleanupOldOutputs(in directory: URL, fileManager: FileManager, now: Date = Date()) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: []
        ) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix("tool_") else { continue }
            let suffix = name.dropFirst(5)
            guard suffix.count >= 12, suffix.prefix(12).allSatisfy({ character -> Bool in
                guard let value = character.unicodeScalars.first?.value, character.unicodeScalars.count == 1 else {
                    return false
                }
                return (48...57).contains(value) || (97...102).contains(value)
            }) else { continue }
            guard let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) > retentionSeconds else { continue }
            try? fileManager.removeItem(at: entry)
        }
    }

    static func formatSize(_ bytes: Int) -> String {
        let kb = Double(bytes) / 1024.0
        if kb < 1 {
            return bytes == 1 ? "1 byte" : "\(bytes) bytes"
        }
        if kb > 1024 {
            return String(format: "%.1f MB", locale: Locale(identifier: "en_US_POSIX"), kb / 1024.0)
        }
        return "\(Int(kb.rounded())) KB"
    }

    static func countLines(_ text: String) -> Int {
        if text.isEmpty { return 0 }
        let bytes = Array(text.utf8)
        var count = 1
        var index = bytes.firstIndex(of: 10) ?? -1
        while index != -1, index < bytes.count - 1 {
            count += 1
            index = nextIndex(of: 10, in: bytes, from: index + 1)
        }
        return count
    }

    static func newlinesIn(_ bytes: [UInt8]) -> Int {
        var count = 0
        var index = nextIndex(of: 10, in: bytes, from: 0)
        while index != -1 {
            count += 1
            index = nextIndex(of: 10, in: bytes, from: index + 1)
        }
        return count
    }

    private static func nextIndex(of byte: UInt8, in bytes: [UInt8], from start: Int) -> Int {
        guard start < bytes.count else { return -1 }
        var index = start
        while index < bytes.count {
            if bytes[index] == byte { return index }
            index += 1
        }
        return -1
    }

    private static func lastIndex(of byte: UInt8, in bytes: [UInt8], before end: Int) -> Int {
        guard end >= 0 else { return -1 }
        var index = min(end, bytes.count - 1)
        while index >= 0 {
            if bytes[index] == byte { return index }
            index -= 1
        }
        return -1
    }

    private static func splitCharacter(
        _ bytes: [UInt8],
        cut: Int,
        running: Bool
    ) -> (start: Int, end: Int?)? {
        let startSearch = max(0, cut - 3)
        var start = cut - 1
        while start >= startSearch {
            let lead = bytes[start]
            if (lead & 0xC0) == 0x80 {
                start -= 1
                continue
            }
            if lead < 0xC2 || lead > 0xF4 { return nil }
            let length = lead < 0xE0 ? 2 : (lead < 0xF0 ? 3 : 4)
            let end = start + length
            if end <= cut { return nil }
            if end <= bytes.count {
                let slice = bytes[start..<end]
                if String(bytes: slice, encoding: .utf8) != nil {
                    return (start, end)
                }
                return nil
            }
            if running {
                return (start, nil)
            }
            return nil
        }
        return nil
    }

    private static func keepEnds(
        head: [UInt8],
        tail: [UInt8],
        tailFrom: Int,
        size: Int,
        maxBytes: Int,
        maxLines: Int
    ) -> Ends {
        let headSize = min(size, Int(ceil(Double(maxBytes) / 2.0)))
        let tailStart = max(0, size - Int(floor(Double(maxBytes) / 2.0)))
        let startLimit = startEnd(
            bytes: head,
            limit: headSize,
            count: Int(ceil(Double(maxLines) / 2.0)),
            whole: headSize == size,
            tailStart: tailStart
        )
        let start = Array(head.prefix(startLimit))
        let from = endStart(
            bytes: tail,
            from: tailStart - tailFrom,
            count: Int(floor(Double(maxLines) / 2.0))
        )
        let end = Array(tail[from...])
        let endCutsLine = !end.isEmpty && tailFrom + from > 0 && from > 0 && tail[from - 1] != 10
        let cut = max(0, size - start.count - end.count)
        return Ends(start: start, end: end, endCutsLine: endCutsLine, cut: cut)
    }

    private static func cutNote(_ ends: Ends, total: Int?, saved: String) -> String {
        let size = formatSize(ends.cut)
        guard let total else {
            return "[\(size) cut; \(saved)]"
        }
        let first = newlinesIn(ends.start) + 1
        let endLines = newlinesIn(ends.end)
            + ((!ends.end.isEmpty && ends.end.last != 10) ? 1 : 0)
        let last = total - endLines + (ends.endCutsLine ? 1 : 0)
        let partly = (!ends.start.isEmpty && ends.start.last != 10) || ends.endCutsLine
        let range = first == last ? "line \(first)" : "lines \(first)-\(last)"
        return "[\(partly ? "part of " : "")\(range) of \(total) cut (\(size)); \(saved)]"
    }

    private static func startEnd(
        bytes: [UInt8],
        limit: Int,
        count: Int,
        whole: Bool,
        tailStart: Int
    ) -> Int {
        let bound = min(limit, bytes.count)
        if bound <= 0 { return 0 }
        var end = 0
        for _ in 0..<count {
            let next = nextIndex(of: 10, in: bytes, from: end)
            if next == -1 || next >= bound {
                if whole { return bound }
                if bound < bytes.count, bytes[bound] == 10, bound + 1 < tailStart {
                    return bound + 1
                }
                let lineEnd = lastIndex(of: 10, in: bytes, before: bound - 1) + 1
                if lineEnd > bound / 2 { return lineEnd }
                if bound > 0, bound < bytes.count, bytes[bound - 1] == 13, bytes[bound] == 10 {
                    return bound - 1
                }
                return splitCharacter(bytes, cut: bound, running: false)?.start ?? bound
            }
            end = next + 1
        }
        return end
    }

    private static func endStart(bytes: [UInt8], from: Int, count: Int) -> Int {
        let minFrom = min(max(0, from), bytes.count)
        if count == 0 || minFrom >= bytes.count { return bytes.count }
        var start = bytes.count - ((bytes.last == 10) ? 1 : 0)
        for _ in 0..<count {
            let previous = start > 0 ? lastIndex(of: 10, in: bytes, before: start - 1) : -1
            if previous < minFrom - 1 {
                if minFrom == 0 || bytes[minFrom - 1] == 10 { return minFrom }
                let lineStart = nextIndex(of: 10, in: bytes, from: minFrom) + 1
                if lineStart > 0, lineStart < bytes.count,
                   lineStart - minFrom < (bytes.count - minFrom) / 2 {
                    return lineStart
                }
                return splitCharacter(bytes, cut: minFrom, running: false)?.end ?? minFrom
            }
            start = previous
        }
        return start + 1
    }
}
