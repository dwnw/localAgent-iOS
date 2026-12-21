import XCTest
@testable import LocalAgent

final class OpenCodeHTMLTests: XCTestCase {
    private func assertConvert(_ html: String, _ expected: String, _ name: String) {
        XCTAssertEqual(OpenCodeHTML.convertHTMLToMarkdown(html), expected, name)
    }

    func testOpencodeConverterCases() {
        assertConvert("<h1>Hello</h1><script>bad()</script><p>world <strong>wide</strong> <product-name>today</product-name></p><style>.bad {}</style>", "# Hello\n\nworld **wide** today", "ports HTML text and markdown conversions without active content")
        assertConvert("<h2>Read <em>this</em></h2><p><a href=\"https://example.com/a (b)\" title=\"Example\">docs</a><br><img src=\"diagram.png\" alt=\"a ] b\"></p><hr><p><del>old</del></p>", "## Read *this*\n\n[docs](https://example.com/a%20\\(b\\) \"Example\")  \n![a \\] b](diagram.png)\n\n---\n\n~~old~~", "renders headings, inline semantics, links, images, breaks, and thematic breaks")
        assertConvert("<p>Use <code>say(`hello`)</code> now.</p><pre><code class=\"language-ts\">const fence = ```\n&amp; stays decoded</code></pre>", "Use ``say(`hello`)`` now.\n\n~~~ts\nconst fence = ```\n& stays decoded\n~~~", "preserves inline and preformatted code verbatim with safe fences")
        assertConvert("<p>Use <code>`x`</code>.</p>", "Use `` `x` ``.", "preserves inline code boundaries for  [\"`x`\",\"`` `x` ``\"]")
        assertConvert("<p>Use <code>`x</code>.</p>", "Use `` `x ``.", "preserves inline code boundaries for  [\"`x\",\"`` `x ``\"]")
        assertConvert("<p>Use <code>x`</code>.</p>", "Use `` x` ``.", "preserves inline code boundaries for  [\"x`\",\"`` x` ``\"]")
        assertConvert("<p>Use <code>`</code>.</p>", "Use `` ` ``.", "preserves inline code boundaries for  [\"`\",\"`` ` ``\"]")
        assertConvert("<p>Use <code>``</code>.</p>", "Use ``` `` ```.", "preserves inline code boundaries for  [\"``\",\"``` `` ```\"]")
        assertConvert("<p>Use <code>``x`</code>.</p>", "Use ``` ``x` ```.", "preserves inline code boundaries for  [\"``x`\",\"``` ``x` ```\"]")
        assertConvert("<p>Use <code>say(`x`)</code>.</p>", "Use ``say(`x`)``.", "preserves inline code boundaries for  [\"say(`x`)\",\"``say(`x`)``\"]")
        assertConvert("<p>Use <code>a``b`c</code>.</p>", "Use ```a``b`c```.", "preserves inline code boundaries for  [\"a``b`c\",\"```a``b`c```\"]")
        assertConvert("<p>Use <code>x</code>.</p>", "Use `x`.", "preserves inline code boundaries for  [\"x\",\"`x`\"]")
        assertConvert("<p>Use <code> x </code>.</p>", "Use `  x  `.", "preserves inline code boundaries for  [\" x \",\"`  x  `\"]")
        assertConvert("<p>Use <code> x</code>.</p>", "Use `  x `.", "preserves inline code boundaries for  [\" x\",\"`  x `\"]")
        assertConvert("<p>Use <code>x </code>.</p>", "Use ` x  `.", "preserves inline code boundaries for  [\"x \",\"` x  `\"]")
        assertConvert("<p>Use <code>   </code>.</p>", "Use `   `.", "preserves inline code boundaries for  [\"   \",\"`   `\"]")
        assertConvert("<p>Use <code> ` </code>.</p>", "Use ``  `  ``.", "preserves inline code boundaries for  [\" ` \",\"``  `  ``\"]")
        assertConvert("<ol start=\"3\"><li>alpha<ul><li>nested <strong>item</strong></li></ul></li><li><p>beta first</p><p>beta second</p></li></ol>", "3. alpha\n\n   - nested **item**\n\n4. beta first\n\n   beta second", "keeps nested ordered and unordered lists structurally readable")
        assertConvert("<blockquote><p>quoted <em>text</em></p><ul><li>point</li></ul></blockquote><table><thead><tr><th>Name</th><th>Value</th></tr></thead><tbody><tr><td>one</td><td><code>1</code></td></tr></tbody></table>", "> quoted *text*\n\n> - point\n\n| Name | Value |\n| --- | --- |\n| one | `1` |", "renders blockquotes and tables as readable Markdown")
        assertConvert("<p>alpha\n  <span>&amp; beta</span> <unknown>caf&eacute;</unknown>&nbsp;gamma 😀</p><p>delta</p>", "alpha & beta café gamma 😀\n\ndelta", "decodes entities and normalizes prose whitespace without joining words")
        assertConvert("<p>before <script><b>bad</b></script><style>bad</style><noscript>bad</noscript><iframe>bad</iframe><object>bad</object><embed src=\"bad\"><meta content=\"bad\"><link href=\"bad\"><template>bad</template> after</p>", "before after", "omits active and fallback content while retaining surrounding prose")
        assertConvert("<p># heading</p><p>1. item</p><p>---</p><p>a | b</p>", "\\# heading\n\n1\\. item\n\n\\---\n\na \\| b", "escapes prose that would otherwise become Markdown structure")
        assertConvert("<blockquote><pre>line  \n\n\nnext</pre><table><tr><td>a|b</td><td>c</td></tr></table></blockquote>", "> ```\n> line  \n> \n> \n> next\n> ```\n\n> | a\\|b | c |\n> | --- | --- |", "preserves code whitespace and quotes every line of multiline blocks")
        assertConvert("<blockquote><p>outer</p><blockquote><p>inner</p></blockquote><p>end</p></blockquote>", "> outer\n>\n> > inner\n>\n> end", "keeps nested blockquotes inside their outer quote")
        assertConvert("<p>a<strong> b</strong> c a <em>b </em>c</p>", "a **b** c a *b* c", "keeps visible whitespace around inline emphasis")
        assertConvert("a<strong> </strong>b a<em> </em>b", "a b a b", "keeps visible whitespace around inline emphasis")
        assertConvert("<pre><b>x</b><i>y</i><del>z</del></pre>", "```\nxyz\n```", "captures formatting elements inside preformatted content as code only")
        assertConvert("<table><tr><td>x<br>y</td><td><code>a|b</code></td><td><p>first</p><p>second</p></td></tr></table>", "| x y | `a\\|b` | first second |\n| --- | --- | --- |", "normalizes multiline table cells without changing their columns")
        assertConvert("<table><tr><th>Parent</th><th>Sibling</th></tr><tr><td>Before<table><tr><th>Key</th><th>Value</th></tr><tr><td>A</td><td>1</td></tr></table>After</td><td>Tail</td></tr></table>", "| Parent | Sibling |\n| --- | --- |\n| Before Key Value A 1 After | Tail |", "flattens nested tables without corrupting the outer table")
        assertConvert("<table>before<tr><td>cell</td></tr>after</table>", "before after\n\n| cell |\n| --- |", "preserves loose text around malformed table rows")
        assertConvert("<table>alpha</table>", "alpha", "preserves loose text around malformed table rows")
        assertConvert("<p>~~~</p><p><strong></strong>content</p><p>~~~</p>", "\\~\\~\\~\n\ncontent\n\n\\~\\~\\~", "escapes tilde fences and removes empty emphasis markers")
        assertConvert("<p>before \00\0 after</p><pre>code</pre>", "before \00\0 after\n\n```\ncode\n```", "does not confuse source NUL text with buffered code")
        assertConvert("<p><code>first\n\n\nsecond  </code></p>", "` first\n\n\nsecond   `", "preserves multiline inline code verbatim")
        assertConvert("<blockquote><code>x</code> y</blockquote>", "> `x` y", "prefixes inline code at the start of a blockquote line")
        assertConvert("<dl><dt><code>socket = new <a href=\"#constructor\">WebSocket</a>(url)</code><dd>Creates one.</dl>", "**` socket = new  `[`WebSocket`](#constructor)`(url)`**\n: Creates one.", "keeps links nested in inline code associated with their text")
        assertConvert("<code><a href=\"#x\">x</a></code> after", "[`x`](#x) after", "keeps links nested in inline code associated with their text")
        assertConvert("<dl><dt><code><var>socket</var> = new <code><a href=\"#constructor\">WebSocket</a></code>(<var>url</var>)</code><dd>Creates one.</dl>", "**` socket = new  `[`WebSocket`](#constructor)`(url)`**\n: Creates one.", "keeps links nested in inline code associated with their text")
        assertConvert("<code>a<a href=\"/x\">b<a href=\"/y\">c</a>d</a>e</code>", "`a`[`b`](/x)[`c`](/y)`de`", "keeps links nested in inline code associated with their text")
        assertConvert("<code>a<a href=\"/x\">b</code>c", "`a`[`b`](/x)c", "keeps links nested in inline code associated with their text")
        assertConvert("<code>a<a href=\"/x\"><div>b</div>c</a>d</code>", "`a`[](/x)\n\n`bcd`", "keeps links nested in inline code associated with their text")
        assertConvert("<ol start=\"0\"><li value=\"4\"><p>first</p><p>continued</p><ul><li><p>nested</p><p>continued nested</p></li></ul></li><li>next</li></ol>", "4. first\n\n   continued\n\n   - nested\n\n     continued nested\n\n5. next", "indents nested list continuations and preserves ordered numbering")
        assertConvert("<a href=\"/docs\">before<div>block</div>after</a>", "[before](/docs)\n\nblock\n\n[after](/docs)", "renders block content outside link syntax")
        assertConvert("<a href=\"/a\">x<a href=\"/b\">y</a>z</a>", "[x](/a)[y](/b)z", "recovers nested anchors without unmatched Markdown syntax")
        assertConvert("<p>a<strong><span> bold</span></strong>c</p>", "a **bold** c", "keeps emphasis whitespace through neutral wrappers")
        assertConvert("<table><tr><td><pre>a|b\nnext</pre></td><td><code>x|y</code></td></tr></table>", "| a\\|b next | `x\\|y` |\n| --- | --- |", "flattens preformatted content inside table cells")
        assertConvert("<strong>😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀</strong>", "**😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀**", "preserves Unicode in inline constructs")
        assertConvert("<a href=\"/docs\">😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀</a>", "[😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀](/docs)", "preserves Unicode in inline constructs")
        assertConvert("<img src=\"image.png\" alt=\"😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀\">", "![😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀](image.png)", "preserves Unicode in inline constructs")
        assertConvert("<code>😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀</code>", "`😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀`", "preserves Unicode in inline constructs")
        assertConvert("<table><tr><th>Name</th></tr><tr><td>xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx</td></tr></table>", "| Name |\n| --- |\n| xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx |", "preserves block content and following lists")
        assertConvert("<ul><li>xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx</li></ul><ul><li>next</li></ul>", "- xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n\n- next", "preserves block content and following lists")
        assertConvert("<pre>xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx</pre>", "```\nxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n```", "preserves block content and following lists")
        assertConvert("<blockquote><pre>````````````````````````````````~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx</pre></blockquote>", "> `````````````````````````````````\n> ````````````````````````````````~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n> `````````````````````````````````", "keeps quoted code with long delimiter runs inside a safe closed fence")
        assertConvert("intro<table><tr><td>x</td></tr></table>outro<blockquote>quote<table><tr><td>cell</td></tr></table></blockquote><ul><li>item<table><tr><td>cell</td></tr></table></li></ul>", "intro\n\n| x |\n| --- |\n\noutro\n\n> quote\n\n> | cell |\n> | --- |\n\n- item\n\n| cell |\n| --- |", "separates reconstructed tables from adjacent inline and quoted content")
        assertConvert("<blockquote><pre>x\nx\nx\nx\nx\nx\nx\nx\nx\nx\nx\nx\nx\nx\nx\nx\n</pre></blockquote><p>tail</p>", "> ```\n> x\n> x\n> x\n> x\n> x\n> x\n> x\n> x\n> x\n> x\n> x\n> x\n> x\n> x\n> x\n> x\n> ```\n\ntail", "keeps multiline quoted code closed before following prose")
        assertConvert("<a href=\"/x\">before<blockquote><p>quote</p></blockquote><ul><li>item</li></ul><pre>code</pre><table><tr><td>cell</td></tr></table>after</a>", "[before](/x)\n\n> quote\n\n- item\n\n```\ncode\n```\n\n| cell |\n| --- |\n\n[after](/x)", "resumes links around every block structure")
        assertConvert("<ol start=\"100\"><li>outer<ul><li>inner</li></ul></li></ol>", "100. outer\n\n     - inner", "indents child lists from the actual parent marker width")
        assertConvert("<table><caption>Cache modes</caption><tr><th>Name</th><th>Meaning</th></tr><tr><td>A</td><td>Local</td></tr></table><dl><dt>Cache</dt><dd>A local store</dd><dt>Origin</dt><dd>The remote source</dd></dl>", "Cache modes\n\n| Name | Meaning |\n| --- | --- |\n| A | Local |\n\n**Cache**\n: A local store\n\n**Origin**\n: The remote source", "renders captions and definition lists with readable boundaries")
        assertConvert("<table><tr><th colspan=\"2\">Group</th></tr><tr><td>A</td><td rowspan=\"2\">Shared</td></tr><tr><td>B</td></tr></table>", "Group\n\nA | Shared\n\nB", "falls back to row-oriented text for table spans")
        assertConvert("<head><title>noise</title></head><body><p>visible</p><div hidden>hidden</div><div aria-hidden=\"true\">aria</div><div aria-hidden=\"false\">shown</div></body>", "visible\n\nshown", "suppresses head and hidden subtrees while retaining visible body content")
        assertConvert("<pre>first<br>second</pre><p><a href=\"/x\" title=\"line one\n  line two\">link</a></p>", "```\nfirst\nsecond\n```\n\n[link](/x \"line one line two\")", "preserves pre breaks and normalizes multiline link titles")
        assertConvert("<details><summary>Closed</summary><p>secret</p></details><details open><summary>Open</summary><p>visible</p></details>", "Closed\n\nOpen\n\nvisible", "renders closed and open details according to visibility")
    }

    func testConverterMatchesOpencodeListNumberAndDigitRules() {
        assertConvert("<ol start=\"0x10\"><li>x</li></ol>", "16. x", "hex list start")
        assertConvert("<ol start=\"010\"><li>x</li></ol>", "10. x", "decimal list start")
        assertConvert("<ol start=\"٣\"><li>x</li></ol>", "1. x", "non-ascii list start")
        assertConvert("<p>٣. item</p>", "٣. item", "non-ascii digits are not list markers")
        assertConvert("<p>3. item</p>", "3\\. item", "ascii digits are escaped")
    }

    func testConverterMatchesOpencodeEntityChunksAndForeignContext() {
        assertConvert("<p>&amp;# h</p>", "&\\# h", "entity boundary escapes following hash")
        assertConvert("<p>&amp- x</p>", "&\\- x", "entity boundary escapes following dash")
        assertConvert("<blockquote><pre>a\rb</pre></blockquote>", "> ```\n> a\r> b\n> ```", "carriage return is a JS line boundary")
        assertConvert("<title><&amp;</title>", "\\<&amp;", "rcdata skips entity after stray less-than")
        assertConvert("<title><b>&amp;</title>", "\\<b\\>&", "rcdata decodes later entities")
        assertConvert("<svg><title>&amp;</title><text>hi</text></svg>", "&hi", "svg title is not rcdata")
        assertConvert("<svg><![CDATA[x]]></svg>", "x", "CDATA is text in foreign context")
        assertConvert("<div><![CDATA[x]]></div>", "", "CDATA is a comment in HTML context")
        assertConvert("<svg><path/><text>hi</text></svg>", "hi", "self-closing SVG elements")
        assertConvert("<svg><foreignObject><p>hello</p></foreignObject></svg>", "hello", "foreignObject integration point")
        assertConvert("<math><mtext>hi</mtext></math>", "hi", "MathML integration point")
    }

    func testConverterPreservesCRLFWhitespaceAndNBMPSemantics() {
        assertConvert("<a href=\"/\">\r\n\r\nGSMArena.com</a>", "[ GSMArena.com](/)", "crlf inline link")
        assertConvert("<table><tr><td>&nbsp;</td><td>x</td></tr></table>", "|  | x |\n| --- | --- |", "nbsp trimmed in table")
    }

    func testConverterBoundedDepthFallback() {
        let html = String(repeating: "<div>", count: 10_005) + "safe<script><b>bad</b>&amp;</script><p>tail &amp;</p>"
        assertConvert(html, "safe tail &", "depth fallback")
        let lists = String(repeating: "<ul><li>item", count: 2_000) + String(repeating: "</li></ul>", count: 2_000)
        XCTAssertLessThan(OpenCodeHTML.convertHTMLToMarkdown(lists).count, lists.count * 4)
    }

    func testInlineCodeBudgetBoundaries() {
        let contentBytes = OpenCodeHTML.maxMarkdownBytes - 64 * 1024
        let prefix = String(repeating: "x", count: contentBytes - 7)
        let output = OpenCodeHTML.convertHTMLToMarkdown("<p>\(prefix)<code>x`</code></p>")
        XCTAssertEqual(String(output.dropFirst(prefix.count)), "``x``")
        XCTAssertLessThanOrEqual(output.utf8.count, OpenCodeHTML.maxMarkdownBytes)
    }

    func testExtractTextFromHTML() {
        XCTAssertEqual(
            OpenCodeHTML.extractTextFromHTML("<h1>Hello</h1><script>bad()</script><p>world <strong>wide</strong> <product-name>today</product-name></p><style>.bad {}</style>"),
            "Helloworld wide today"
        )
    }
}
