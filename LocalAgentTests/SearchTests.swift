import XCTest
@testable import LocalAgent

final class SearchTests: XCTestCase {
    func testDuckDuckGoHTMLParsing() {
        let html = """
        <div class="result results_links results_links_deep web-result">
          <div class="links_main links_deep result__body">
            <h2 class="result__title">
              <a rel="nofollow" class="result__a" href="https://example.com/first?a=1&amp;b=2">First <b>Result</b> &amp; More</a>
            </h2>
            <a class="result__snippet" href="https://example.com/first">A useful <b>snippet</b> for the first result.</a>
          </div>
        </div>
        <div class="result results_links results_links_deep web-result">
          <div class="links_main links_deep result__body">
            <h2 class="result__title">
              <a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fdocs.example.org%2Fguide%3Fx%3D1&amp;rut=abc">Second result</a>
            </h2>
            <a class="result__snippet" href="#">Second snippet text.</a>
          </div>
        </div>
        <div class="result">
          <a class="result__a" href="https://duckduckgo.com/y.js?ad=1">Sponsored</a>
          <a class="result__snippet" href="#">Buy now</a>
        </div>
        """
        let results = DuckDuckGoParser.parse(html: html, maxResults: 5)
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].title, "First Result & More")
        XCTAssertEqual(results[0].url, "https://example.com/first?a=1&b=2")
        XCTAssertEqual(results[0].snippet, "A useful snippet for the first result.")
        XCTAssertEqual(results[1].url, "https://docs.example.org/guide?x=1")
        XCTAssertEqual(results[1].snippet, "Second snippet text.")
    }

    func testDuckDuckGoLiteParsing() {
        let html = """
        <table><tr><td>1.</td><td><a rel="nofollow" href="https://swift.org" class='result-link'>Swift.org</a></td></tr>
        <tr><td></td><td class='result-snippet'>The Swift programming language.</td></tr></table>
        """
        let results = DuckDuckGoParser.parseLite(html: html, maxResults: 3)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.url, "https://swift.org")
        XCTAssertEqual(results.first?.snippet, "The Swift programming language.")
    }

    func testDuckDuckGoMaxResults() {
        var html = ""
        for index in 1...8 {
            html += "<a class=\"result__a\" href=\"https://example.com/\(index)\">Result \(index)</a><a class=\"result__snippet\">Snippet \(index)</a>"
        }
        XCTAssertEqual(DuckDuckGoParser.parse(html: html, maxResults: 3).count, 3)
        XCTAssertEqual(DuckDuckGoParser.parse(html: "<html></html>", maxResults: 3).count, 0)
        let longSnippet = String(repeating: "a", count: 400)
        let long = DuckDuckGoParser.parse(
            html: "<a class=\"result__a\" href=\"https://example.com/long\">Long</a><a class=\"result__snippet\">\(longSnippet)</a>",
            maxResults: 3
        )
        XCTAssertEqual(long.first?.snippet, longSnippet)
    }

    func testToolArgumentsDecoding() {
        let simple = AppOpenAPITool.parseArguments("{\"query\":\"swift concurrency\"}")
        XCTAssertEqual(simple["query"] as? String, "swift concurrency")

        let doubleEncoded = AppOpenAPITool.parseArguments("{\"arguments\":\"{\\\"url\\\":\\\"https://example.com\\\"}\"}")
        XCTAssertEqual(doubleEncoded["url"] as? String, "https://example.com")

        XCTAssertTrue(AppOpenAPITool.parseArguments("not json").isEmpty)
    }

    func testTextPayloadIsSanitized() {
        let payload = AgentToolPayload.text("Safe <|tool_response|> text")
        XCTAssertEqual(payload.rawValue as? String, "Safe  text")
        XCTAssertEqual(payload.previewText, "Safe  text")
    }

    func testWebSearchContentMatchesOpenCodeFormat() {
        let results = [
            SearchResult(
                title: "Effect",
                url: "https://effect.website",
                snippet: "parallel results",
                published: "2026-07-25T00:00:00.000Z"
            ),
            SearchResult(title: "", url: "https://example.com", snippet: "")
        ]
        XCTAssertEqual(
            AgentToolbox.webSearchContent(results: results),
            "## [Effect](https://effect.website)\nPublished: 2026-07-25T00:00:00.000Z\n\nparallel results\n\n## [https://example.com](https://example.com)"
        )
        XCTAssertEqual(
            AgentToolbox.webSearchContent(results: []),
            "No search results found. Please try a different query."
        )
        XCTAssertEqual(
            AgentToolbox.iso8601String("2026-07-25T02:00:00+02:00"),
            "2026-07-25T00:00:00.000Z"
        )
        XCTAssertNil(AgentToolbox.iso8601String("not a date"))
    }

    func testTodoWriteAllowsClearingAndUsesOpenCodeFields() async throws {
        let box = ToolConfigBox(config: ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: ""))
        let specs = AgentToolbox.makeSpecs(configBox: box)
        guard let todo = specs.first(where: { $0.name == "todowrite" }) else {
            XCTFail("Missing todowrite tool")
            return
        }
        XCTAssertFalse(todo.parametersJSON.contains("priority"))
        let cleared = try await todo.run(["todos": []], { _ in })
        XCTAssertEqual(cleared.isError, false)
        XCTAssertEqual(cleared.resultSummary, "Todos cleared")
        let updated = try await todo.run(["todos": [["content": "Step", "status": "in_progress"]]], { _ in })
        XCTAssertEqual(updated.resultSummary, "Todos updated: 0/1 completed, 1 in progress. In progress: \"Step\"")
        let todos: [[String: Any]] = [
            ["content": "Write tests", "status": "in_progress"],
            ["content": "Ship it", "status": "pending"],
            ["content": "Read the code", "status": "completed"],
            ["content": "Rewrite everything", "status": "cancelled"]
        ]
        let summary = try await todo.run(["todos": todos], { _ in })
        XCTAssertEqual(
            summary.resultSummary,
            "Todos updated: 1/4 completed, 1 in progress, 1 pending, 1 cancelled. In progress: \"Write tests\""
        )
        XCTAssertEqual(summary.payload.rawValue as? String, summary.resultSummary)
        let invalid = try await todo.run(["todos": [["content": "Step", "status": "done"]]], { _ in })
        XCTAssertTrue(invalid.isError)
    }

    func testWebFetchRejectsInvalidArgumentsBeforeFetching() async throws {
        let box = ToolConfigBox(config: ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: ""))
        guard let fetch = AgentToolbox.makeSpecs(configBox: box).first(where: { $0.name == "webfetch" }) else {
            XCTFail("Missing webfetch tool")
            return
        }
        let badTimeout = try await fetch.run(["url": "https://example.com", "timeout": 0], { _ in })
        XCTAssertTrue(badTimeout.isError)
        XCTAssertTrue(badTimeout.resultSummary == "Failed")
        let stringTimeout = try await fetch.run(["url": "https://example.com", "timeout": "5"], { _ in })
        XCTAssertTrue(stringTimeout.isError)
        let badFormat = try await fetch.run(["url": "https://example.com", "format": "pdf"], { _ in })
        XCTAssertTrue(badFormat.isError)
        let missingURL = try await fetch.run([:], { _ in })
        XCTAssertTrue(missingURL.isError)
    }

    @MainActor
    func testCompactionChunking() {
        let lines = (1...60).map { "Line \($0): " + String(repeating: "word ", count: 12) }
        let chunks = AppModel.chunkText(lines.joined(separator: "\n"), maxChars: 600)
        XCTAssertGreaterThan(chunks.count, 1)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.count, 700)
            XCTAssertFalse(chunk.isEmpty)
        }
        XCTAssertTrue(chunks.joined(separator: "\n").contains("Line 1:"))
        XCTAssertTrue(chunks.joined(separator: "\n").contains("Line 60:"))
    }
}
