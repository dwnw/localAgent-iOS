import XCTest
@testable import LocalAgent

final class ToolOutputTests: XCTestCase {
    func testFitsWithoutTruncation() {
        let small = ToolOutputTruncator.truncate("small")
        XCTAssertFalse(small.truncated)
        XCTAssertEqual(small.text, "small")
        XCTAssertNil(small.outputPath)

        let trailing = ToolOutputTruncator.truncate("one\ntwo\n", maxLines: 2, maxBytes: 1000)
        XCTAssertFalse(trailing.truncated)
        XCTAssertEqual(trailing.text, "one\ntwo\n")
    }

    func testKeepsStartAndEndLinesAroundOneCutMarkerAndSavesFullOutput() throws {
        let lines = (1...100).map { "line \($0)" }
        let full = lines.joined(separator: "\n")
        let result = ToolOutputTruncator.truncate(full, maxLines: 10, maxBytes: 100_000)
        XCTAssertTrue(result.truncated)
        let path = try XCTUnwrap(result.outputPath)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), full)
        let cut = lines[5..<95].joined(separator: "\n").utf8.count + 1
        XCTAssertEqual(
            result.text,
            [
                lines[0..<5].joined(separator: "\n"),
                "[lines 6-95 of 100 cut (\(cut) bytes); full output saved to \(path)]",
                lines[95..<100].joined(separator: "\n")
            ].joined(separator: "\n\n")
        )
    }

    func testCutsSingleLongLineOnUTF8CharacterBoundaries() {
        let long = ToolOutputTruncator.truncate(
            String(repeating: "a", count: 3000) + String(repeating: "b", count: 3000),
            maxLines: 100,
            maxBytes: 1000
        )
        XCTAssertTrue(long.text.hasPrefix(String(repeating: "a", count: 500) + "\n\n[part of line 1 of 1 cut (5 KB); full output saved to "))
        XCTAssertTrue(long.text.hasSuffix("\n\n" + String(repeating: "b", count: 500)))

        let checks = ToolOutputTruncator.truncate(String(repeating: "✓", count: 1000), maxLines: 100, maxBytes: 1000)
        XCTAssertTrue(checks.text.hasPrefix(String(repeating: "✓", count: 166) + "\n\n[part of line 1 of 1 cut (2 KB); full output saved to "))

        let emoji = ToolOutputTruncator.truncate(String(repeating: "😀", count: 1000), maxLines: 100, maxBytes: 1000)
        XCTAssertTrue(emoji.text.hasPrefix(String(repeating: "😀", count: 125) + "\n\n[part of line 1 of 1 cut (3 KB); full output saved to "))
    }

    func testSnapsToWholeLinesAndHandlesSmallLimitsAndCRLF() {
        let text = [
            String(repeating: "a", count: 300),
            String(repeating: "x", count: 5000),
            String(repeating: "b", count: 300)
        ].joined(separator: "\n")
        let snapped = ToolOutputTruncator.truncate(text, maxLines: 100, maxBytes: 1000)
        XCTAssertTrue(snapped.text.hasPrefix("a" + String(repeating: "a", count: 299) + "\n\n[line 2 of 3 cut (5 KB); "))
        XCTAssertTrue(snapped.text.hasSuffix("\n\n" + String(repeating: "b", count: 300)))

        let zero = ToolOutputTruncator.truncate("secret", maxLines: 0, maxBytes: 1000)
        XCTAssertTrue(zero.text.hasPrefix("[line 1 of 1 cut (6 bytes); full output saved to "))
        let one = ToolOutputTruncator.truncate("one\ntwo\nthree", maxLines: 1, maxBytes: 1000)
        XCTAssertTrue(one.text.hasPrefix("one\n\n[lines 2-3 of 3 cut (9 bytes); full output saved to "))
        let two = ToolOutputTruncator.truncate("one\ntwo\nthree", maxLines: 2, maxBytes: 1000)
        XCTAssertTrue(two.text.hasPrefix("one\n\n[line 2 of 3 cut (4 bytes); full output saved to "))
        XCTAssertTrue(two.text.hasSuffix("\n\nthree"))
        let tiny = ToolOutputTruncator.truncate(String(repeating: "a", count: 200), maxLines: 100, maxBytes: 20)
        XCTAssertTrue(tiny.text.hasPrefix(String(repeating: "a", count: 10) + "\n\n[part of line 1 of 1 cut (180 bytes); full output saved to "))
        XCTAssertTrue(tiny.text.hasSuffix("\n\n" + String(repeating: "a", count: 10)))
        let zeroBytes = ToolOutputTruncator.truncate("secret", maxLines: 100, maxBytes: 0)
        XCTAssertTrue(zeroBytes.text.hasPrefix("[line 1 of 1 cut (6 bytes); full output saved to "))

        let crlf = ToolOutputTruncator.truncate("one\r\ntwo\r\nthree\r\nfour", maxLines: 2, maxBytes: 1000)
        XCTAssertTrue(crlf.text.hasPrefix("one\n\n[lines 2-3 of 4 cut (12 bytes); "))
        let blank = ToolOutputTruncator.truncate("a\n\n\nb", maxLines: 2, maxBytes: 1000)
        XCTAssertTrue(blank.text.hasPrefix("a\n\n[lines 2-3 of 4 cut (2 bytes); "))
        let trailing = ToolOutputTruncator.truncate("one\ntwo\nthree\nfour\n", maxLines: 2, maxBytes: 1000)
        XCTAssertTrue(trailing.text.hasPrefix("one\n\n[lines 2-3 of 4 cut (10 bytes); "))
    }
}
