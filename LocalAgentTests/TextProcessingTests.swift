import XCTest
@testable import LocalAgent

final class TextProcessingTests: XCTestCase {
    func testDecodeEntities() {
        XCTAssertEqual(HTMLText.decodeEntities("Tom &amp; Jerry &lt;3 &#39;quoted&#39; &#x1F600;"), "Tom & Jerry <3 'quoted' 😀")
        XCTAssertEqual(HTMLText.decodeEntities("No entities here"), "No entities here")
        XCTAssertEqual(HTMLText.decodeEntities("&nbsp;a&mdash;b&hellip;"), "\u{00A0}a—b…")
        XCTAssertEqual(OpenCodeHTML.decodeEntities("&ampx &notit; &#128;"), "&x ¬it; €")
        XCTAssertEqual(OpenCodeHTML.decodeEntities("a&ampb=2", inAttribute: true), "a&ampb=2")
        XCTAssertEqual(OpenCodeHTML.decodeEntities("a&amp b=2", inAttribute: true), "a& b=2")
    }

    func testStripTagsKeepsParagraphsAndLists() {
        let html = """
        <div><h1>Title</h1><p>First <b>bold</b> paragraph.</p>
        <ul><li>One</li><li>Two &amp; three</li></ul>
        <script>alert("bad")</script><style>.x{color:red}</style>
        </div>
        """
        let text = HTMLText.stripTags(html)
        XCTAssertTrue(text.contains("Title"))
        XCTAssertTrue(text.contains("First bold paragraph."))
        XCTAssertTrue(text.contains("• One"))
        XCTAssertTrue(text.contains("• Two & three"))
        XCTAssertFalse(text.lowercased().contains("alert"))
        XCTAssertFalse(text.contains("color:red"))
    }

    func testStripTagsKeepsTableCellSeparators() {
        let html = "<table><tr><td>Battery</td><td>5000 mAh</td></tr><tr><td>Display</td><td>6.9-inch</td></tr></table>"
        let text = HTMLText.stripTags(html)
        XCTAssertTrue(text.contains("Battery | 5000 mAh"))
        XCTAssertTrue(text.contains("Display | 6.9-inch"))
    }

    func testOpenCodeHTMLExtractText() {
        let html = "<h1>Hello</h1><script>bad()</script><p>world <strong>wide</strong> <product-name>today</product-name></p><style>.bad {}</style>"
        XCTAssertEqual(OpenCodeHTML.extractTextFromHTML(html), "Helloworld wide today")
        XCTAssertEqual(OpenCodeHTML.convertHTMLToMarkdown(html), "# Hello\n\nworld **wide** today")
    }

    func testURLSafetyBlocksAlternateIPFormsAndIPv4MappedIPv6() {
        let blocked = [
            "http://2130706433/",
            "http://0x7f000001/",
            "http://127.1/",
            "http://0177.0.0.1/",
            "http://10.1/",
            "http://[::ffff:127.0.0.1]/",
            "http://[::ffff:7f00:1]/",
            "http://[fd00::1]/",
            "http://[fe80::1]/"
        ]
        for url in blocked {
            XCTAssertNil(URLSafety.normalizedPublicURL(from: url), "Expected blocked: \(url)")
        }
        XCTAssertNotNil(URLSafety.normalizedPublicURL(from: "https://8.8.8.8/"))
        XCTAssertNotNil(URLSafety.normalizedPublicURL(from: "https://[2606:4700:4700::1111]/"))
    }

    func testMarkdownBlocks() {
        let markdown = """
        # Heading

        A paragraph with **bold** text.

        - First item
        - Second item

        1. Step one
        2. Step two

        > A quoted line

        ```swift
        let x = 1
        ```

        ---
        """
        let blocks = MarkdownParser.parse(markdown)
        XCTAssertEqual(blocks.first, .heading(level: 1, text: "Heading"))
        XCTAssertTrue(blocks.contains(.paragraph("A paragraph with **bold** text.")))
        XCTAssertTrue(blocks.contains(.bulletList(["First item", "Second item"])))
        XCTAssertTrue(blocks.contains(.numberedList(["Step one", "Step two"])))
        XCTAssertTrue(blocks.contains(.quote("A quoted line")))
        XCTAssertTrue(blocks.contains(.codeBlock(language: "swift", code: "let x = 1")))
        XCTAssertTrue(blocks.contains(.divider))
    }

    func testMarkdownUnclosedFenceDoesNotCrash() {
        let blocks = MarkdownParser.parse("```python\nprint(1)\nprint(2)")
        XCTAssertEqual(blocks, [.codeBlock(language: "python", code: "print(1)\nprint(2)")])
    }

    func testMarkdownParsesTablesWithAlignment() {
        let markdown = """
        Before

        | Feature | iPhone 16 | iPhone 17 |
        | :--- | :---: | ---: |
        | Display | 6.1-inch | 6.3-inch |
        | Battery | 3561 mAh | 4200 mAh |

        After
        """
        let blocks = MarkdownParser.parse(markdown)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks[0], .paragraph("Before"))
        XCTAssertEqual(
            blocks[1],
            .table(
                headers: ["Feature", "iPhone 16", "iPhone 17"],
                rows: [
                    ["Display", "6.1-inch", "6.3-inch"],
                    ["Battery", "3561 mAh", "4200 mAh"]
                ],
                alignments: [.left, .center, .right]
            )
        )
        XCTAssertEqual(blocks[2], .paragraph("After"))
    }

    func testMarkdownParsesTableWithoutOuterPipesAndEscapedPipes() {
        let markdown = """
        Spec | Value
        --- | ---
        Camera \\| Zoom | 5x
        """
        let blocks = MarkdownParser.parse(markdown)
        XCTAssertEqual(
            blocks,
            [
                .table(
                    headers: ["Spec", "Value"],
                    rows: [["Camera | Zoom", "5x"]],
                    alignments: [.left, .left]
                )
            ]
        )
    }

    func testMarkdownIncompleteTableStaysParagraph() {
        let markdown = """
        | Feature | Value |
        | Display | 6.1-inch |
        """
        let blocks = MarkdownParser.parse(markdown)
        XCTAssertEqual(blocks, [.paragraph("| Feature | Value |\n| Display | 6.1-inch |")])
    }

    func testURLSafety() {
        XCTAssertNotNil(URLSafety.normalizedPublicURL(from: "example.com/article"))
        XCTAssertNotNil(URLSafety.normalizedPublicURL(from: "https://en.wikipedia.org/wiki/Swift_(programming_language)"))
        XCTAssertNil(URLSafety.normalizedPublicURL(from: "http://localhost:8080/admin"))
        XCTAssertNil(URLSafety.normalizedPublicURL(from: "http://127.0.0.1/"))
        XCTAssertNil(URLSafety.normalizedPublicURL(from: "http://192.168.1.1/"))
        XCTAssertNil(URLSafety.normalizedPublicURL(from: "http://10.0.0.5/"))
        XCTAssertNil(URLSafety.normalizedPublicURL(from: "http://172.20.1.4/"))
        XCTAssertNil(URLSafety.normalizedPublicURL(from: "http://printer.local/"))
        XCTAssertNil(URLSafety.normalizedPublicURL(from: "file:///etc/passwd"))
        XCTAssertNil(URLSafety.normalizedPublicURL(from: "javascript:alert(1)"))
        XCTAssertNil(URLSafety.normalizedPublicURL(from: "https://user:pass@example.com/private"))
        XCTAssertEqual(
            URLSafety.normalizedPublicURL(from: "https://example.com/page#section")?.absoluteString,
            "https://example.com/page"
        )
    }
}
