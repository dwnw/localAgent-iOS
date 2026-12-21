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
    }

    func testToolArgumentsDecoding() {
        let simple = AppOpenAPITool.parseArguments("{\"query\":\"swift concurrency\",\"max_results\":3}")
        XCTAssertEqual(simple["query"] as? String, "swift concurrency")
        XCTAssertEqual((simple["max_results"] as? NSNumber)?.intValue, 3)

        let doubleEncoded = AppOpenAPITool.parseArguments("{\"arguments\":\"{\\\"url\\\":\\\"https://example.com\\\"}\"}")
        XCTAssertEqual(doubleEncoded["url"] as? String, "https://example.com")

        XCTAssertTrue(AppOpenAPITool.parseArguments("not json").isEmpty)
    }

    func testToolPayloadsAreStructuredAndSanitized() {
        let search = AgentToolPayload.results([
            ["number": "1", "title": "Result", "url": "https://example.com", "snippet": "Snippet"]
        ])
        let rows = search.rawValue as? [Any]
        let first = rows?.first as? [String: Any]
        XCTAssertEqual(first?["number"] as? String, "1")
        XCTAssertEqual(first?["url"] as? String, "https://example.com")

        let fetched = AgentToolPayload.object([
            "title": "Page",
            "content": "Safe <|tool_response|> text"
        ])
        let object = fetched.rawValue as? [String: Any]
        XCTAssertEqual(object?["content"] as? String, "Safe  text")
        XCTAssertEqual(fetched.previewText, "Safe  text")

        let research = AgentToolPayload.research(
            query: "compare phones",
            searches: ["a", "b"],
            aspects: ["camera", "battery"],
            highlights: [["aspect": "camera", "source": "1", "text": "Better zoom"]],
            sources: [["number": "1", "title": "Review", "url": "https://example.com", "evidence": "Details"]]
        )
        let researchObject = research.rawValue as? [String: Any]
        XCTAssertEqual(researchObject?["query"] as? String, "compare phones")
        XCTAssertEqual(researchObject?["aspects"] as? [String], ["camera", "battery"])
        let sourceObjects = researchObject?["sources"] as? [Any]
        let firstSource = sourceObjects?.first as? [String: Any]
        XCTAssertEqual(firstSource?["number"] as? String, "1")
        XCTAssertTrue(research.previewText.contains("Planned searches"))
        XCTAssertTrue(research.previewText.contains("Aspect highlights"))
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
        XCTAssertEqual(updated.resultSummary, "Todos updated: 0/1 completed")
    }

    func testSearchPayloadMarksRanksAsNonCitations() {
        let payload = AgentToolPayload.search(
            query: "swift",
            results: [[
                "rank": "1",
                "title": "Swift",
                "url": "https://swift.org",
                "domain": "swift.org",
                "snippet": "The Swift programming language."
            ]]
        )
        let object = payload.rawValue as? [String: Any]
        XCTAssertEqual(object?["query"] as? String, "swift")
        XCTAssertTrue((object?["note"] as? String ?? "").contains("leads only"))
        let rows = object?["results"] as? [Any]
        XCTAssertEqual((rows?.first as? [String: Any])?["rank"] as? String, "1")
        XCTAssertTrue(payload.previewText.contains("ranks are not citations"))
    }

    func testToolConfigSourceNumbersAreStable() {
        let box = ToolConfigBox(config: ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: ""))
        box.resetSourceNumbers(["https://a.example/page": 2])
        XCTAssertEqual(box.sourceNumber(for: "https://a.example/page"), 2)
        XCTAssertEqual(box.sourceNumber(for: "https://b.example/page"), 3)
        XCTAssertEqual(box.sourceNumber(for: "https://b.example/page"), 3)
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
