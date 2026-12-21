import XCTest
@testable import LocalAgent

final class TextProcessingTests: XCTestCase {
    func testDecodeEntities() {
        XCTAssertEqual(HTMLText.decodeEntities("Tom &amp; Jerry &lt;3 &#39;quoted&#39; &#x1F600;"), "Tom & Jerry <3 'quoted' 😀")
        XCTAssertEqual(HTMLText.decodeEntities("No entities here"), "No entities here")
        XCTAssertEqual(HTMLText.decodeEntities("&nbsp;a&mdash;b&hellip;"), " a—b…")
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

    func testExtractReadableTextPrefersArticle() {
        let html = """
        <html><head><title>  Example &amp; Co  </title><style>.a{}</style></head>
        <body>
          <nav>Home About Contact</nav>
          <article><h2>Real story</h2><p>\(String(repeating: "Meaningful sentence here. ", count: 40))</p></article>
          <footer>Copyright</footer>
        </body></html>
        """
        let extracted = HTMLText.extractReadableText(from: html, maxLength: 4000)
        XCTAssertEqual(extracted.title, "Example & Co")
        XCTAssertTrue(extracted.text.contains("Real story"))
        XCTAssertTrue(extracted.text.contains("Meaningful sentence here."))
        XCTAssertFalse(extracted.text.contains("Copyright"))
    }

    func testExtractReadableTextPicksMainArticleOverTeaserCards() {
        let html = """
        <html><head><title>News</title></head>
        <body>
          <nav>Home · World · Sport</nav>
          <article><h3>Related teaser</h3><p>Short teaser card with a link <a href="/other">Read more</a>.</p></article>
          <main>
            <article>
              <h1>Full report</h1>
              <p>\(String(repeating: "The verified report contains important details. ", count: 30))</p>
              <aside>Subscribe to our newsletter!</aside>
            </article>
          </main>
          <footer>Copyright 2026</footer>
        </body></html>
        """
        let extracted = HTMLText.extractReadableText(from: html, maxLength: 8000)
        XCTAssertTrue(extracted.text.contains("Full report"))
        XCTAssertTrue(extracted.text.contains("verified report"))
        XCTAssertFalse(extracted.text.contains("Related teaser"))
        XCTAssertFalse(extracted.text.contains("Subscribe to our newsletter"))
        XCTAssertFalse(extracted.text.contains("Copyright 2026"))
        XCTAssertFalse(extracted.text.contains("World · Sport"))
    }

    func testExtractPublishedDateFromMetadata() {
        let metaHTML = """
        <html><head>
        <meta property="article:published_time" content="2026-03-14T09:30:00Z">
        </head><body><p>Story</p></body></html>
        """
        XCTAssertEqual(HTMLText.extractPublishedDate(from: metaHTML), "2026-03-14")

        let jsonLD = """
        <script type="application/ld+json">{"@type":"Article","datePublished":"2025-11-02T12:00:00Z"}</script>
        """
        XCTAssertEqual(HTMLText.extractPublishedDate(from: jsonLD), "2025-11-02")
        XCTAssertNil(HTMLText.extractPublishedDate(from: "<html><body>No date</body></html>"))
    }

    func testExtractReadableTextUsesMetaDescriptionForSparsePages() {
        let html = """
        <html><head><title>App shell</title>
        <meta name="description" content="A concise description of the page that needs JavaScript.">
        </head><body><div id="root">Loading…</div></body></html>
        """
        let extracted = HTMLText.extractReadableText(from: html, maxLength: 8000)
        XCTAssertTrue(extracted.text.contains("concise description"))
    }

    func testExtractMarkdownPreservesStructure() {
        let html = """
        <html><head><title>Specs</title></head><body>
        <article>
          <h1>Heading</h1>
          <p>Check <a href="https://example.com">link</a> and <strong>bold</strong>.</p>
          <ul><li>One</li><li>Two</li></ul>
          <table><tr><th>Spec</th><th>Value</th></tr><tr><td>Display</td><td>6.1-inch</td></tr></table>
        </article>
        </body></html>
        """
        let result = HTMLText.extractMarkdown(from: html, maxLength: 4000)
        XCTAssertEqual(result.title, "Specs")
        XCTAssertTrue(result.text.contains("# Heading"))
        XCTAssertTrue(result.text.contains("[link](https://example.com)"))
        XCTAssertTrue(result.text.contains("**bold**"))
        XCTAssertTrue(result.text.contains("- One\n- Two"))
        XCTAssertTrue(result.text.contains("| Spec | Value |\n| --- | --- |\n| Display | 6.1-inch |"))
        XCTAssertFalse(result.text.contains("Specs"))
    }

    func testExtractMarkdownStructuredComparisonSelectsMentionedProducts() {
        let html = """
        <div class="backport-group compare-section">
          <div class="backport-row">
            <div data-type="products" class="cell-item"><div data-store-value="">iPhone 15</div></div>
            <div data-type="products" class="cell-item"><div data-store-value="">iPhone 16</div></div>
            <div data-type="products" class="cell-item"><div data-store-value="">iPhone 17</div></div>
          </div>
          <div class="backport-row">
            <div data-type="features"><div data-store-value="">Processor: Chip</div></div>
            <div class="cell-item"><div data-store-value="">A16</div></div>
            <div class="cell-item"><div data-store-value="">A18</div></div>
            <div class="cell-item"><div data-store-value="">A19</div></div>
          </div>
          <div class="backport-row">
            <div data-type="features"><div data-store-value="">Battery: Playback</div></div>
            <div class="cell-item"><div data-store-value="">20 hours</div></div>
            <div class="cell-item"><div data-store-value="">22 hours</div></div>
            <div class="cell-item"><div data-store-value="">26 hours</div></div>
          </div>
          <div class="backport-row">
            <div data-type="features"><div data-store-value="">Price</div></div>
            <div class="cell-item"><div data-store-value="">{IPHONE15}From $price.display.smart</div></div>
            <div class="cell-item"><div data-store-value="">{IPHONE16}From $price.display.smart</div></div>
            <div class="cell-item"><div data-store-value="">{IPHONE17}From $price.display.smart</div></div>
          </div>
        </div>
        """
        let result = HTMLText.extractMarkdown(
            from: html,
            maxLength: 2000,
            focusQuery: "Compare the iPhone 15 and iPhone 16 base models"
        )
        XCTAssertTrue(result.text.contains("| Feature | iPhone 15 | iPhone 16 |"))
        XCTAssertTrue(result.text.contains("| Processor: Chip | A16 | A18 |"))
        XCTAssertTrue(result.text.contains("| Battery: Playback | 20 hours | 22 hours |"))
        XCTAssertFalse(result.text.contains("iPhone 17"))
        XCTAssertFalse(result.text.contains("$price"))
    }

    func testExtractMarkdownKeepsKeySpecsWhenTrimmingLargeSpecTables() {
        let filler = (1...80).map { "4G bands: 1, 2, 3, 4, 5, 6, 7, 8, 9, \($0) - A\($0)" }
            .joined(separator: "</td></tr><tr><td>")
        let html = """
        <html><body>
        <nav>Home Compare News</nav>
        <article><h1>Phone comparison</h1>
        <table>
        <tr><th>Display</th><th>6.1 inch OLED</th><th>6.3 inch OLED</th></tr>
        <tr><td>Processor</td><td>A16 chip</td><td>A18 chip</td></tr>
        <tr><td>Camera</td><td>48 MP</td><td>48 MP</td></tr>
        <tr><td>Battery</td><td>3349 mAh</td><td>3561 mAh</td></tr>
        <tr><td>Network</td><td>\(filler)</td><td>\(filler)</td></tr>
        </table>
        <p><a href="/rivals">Popular rivals</a></p>
        </article>
        <footer>Copyright</footer>
        </body></html>
        """
        let result = HTMLText.extractMarkdown(from: html, maxLength: 1200)
        XCTAssertTrue(result.text.contains("Processor"))
        XCTAssertTrue(result.text.contains("A18"))
        XCTAssertTrue(result.text.contains("Camera"))
        XCTAssertTrue(result.text.contains("Battery"))
        XCTAssertFalse(result.text.contains("Copyright"))
        XCTAssertFalse(result.text.contains("Popular rivals"))
    }

    func testExtractMarkdownSelectsMainContentAndSkipsBoilerplate() {
        let html = """
        <html><head><title>Review</title><style>.x{}</style></head><body>
        <nav>Home About Contact</nav>
        <div class="sidebar"><a href="/1">Link one</a><a href="/2">Link two</a><a href="/3">Link three</a></div>
        <article>
          <h1>Main Review</h1>
          <p>Read the <a href="https://example.com/full">full details</a>.</p>
          <img src="https://example.com/img.png" alt="Product photo">
          <hr>
          <p>\(String(repeating: "Detailed analysis sentence. ", count: 20))</p>
        </article>
        <footer>Copyright footer</footer>
        </body></html>
        """
        let result = HTMLText.extractMarkdown(from: html, maxLength: 8000)
        XCTAssertEqual(result.title, "Review")
        XCTAssertTrue(result.text.contains("# Main Review"))
        XCTAssertTrue(result.text.contains("[full details](https://example.com/full)"))
        XCTAssertTrue(result.text.contains("![Product photo](https://example.com/img.png)"))
        XCTAssertTrue(result.text.contains("---"))
        XCTAssertFalse(result.text.contains("Link one"))
        XCTAssertFalse(result.text.contains("Copyright footer"))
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

    func testTruncateAtBoundary() {
        let text = (1...40).map { "Sentence number \($0) is here." }.joined(separator: " ")
        let truncated = HTMLText.truncateForAgent(text, maxLength: 200)
        XCTAssertTrue(truncated.hasSuffix("[Content truncated at 200 characters]"))
        XCTAssertLessThanOrEqual(truncated.count, 260)
        XCTAssertTrue(truncated.contains("Sentence number 1"))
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
