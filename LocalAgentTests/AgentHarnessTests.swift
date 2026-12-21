import XCTest
@testable import LocalAgent

final class AgentHarnessTests: XCTestCase {
    func testResearchPlanParsing() {
        let raw = """
        ```json
        {"thought": "Need official specs pages", "search_queries": ["iPhone 18 Pro specs GSMArena"], "fetch_urls": ["https://www.apple.com/iphone-18-pro/specs/"], "focus": ["battery capacity"], "entities": ["iPhone 18 Pro"], "done": false}
        ```
        """
        let plan = LLMEngine.parseResearchPlan(raw)
        XCTAssertEqual(plan?.thought, "Need official specs pages")
        XCTAssertEqual(plan?.searchQueries, ["iPhone 18 Pro specs GSMArena"])
        XCTAssertEqual(plan?.fetchURLs, ["https://www.apple.com/iphone-18-pro/specs/"])
        XCTAssertEqual(plan?.focus, ["battery capacity"])
        XCTAssertEqual(plan?.entities, ["iPhone 18 Pro"])
        XCTAssertEqual(plan?.done, false)

        XCTAssertNil(LLMEngine.parseResearchPlan("no json here"))
    }

    func testResearchPlanParsingHandlesTextAndToolActionFormats() {
        let textPlan = LLMEngine.parseResearchPlan(
            """
            Thought: Search for the official page
            Search: Pixel 10 specifications
            Fetch: https://example.com/pixel
            Focus: battery capacity, display size
            Done: false
            """
        )
        XCTAssertEqual(textPlan?.searchQueries, ["Pixel 10 specifications"])
        XCTAssertEqual(textPlan?.fetchURLs, ["https://example.com/pixel"])
        XCTAssertEqual(textPlan?.focus, ["battery capacity", "display size"])
        XCTAssertEqual(textPlan?.done, false)

        let actionPlan = LLMEngine.parseResearchPlan(
            """
            [{"tool":"search","query":"Pixel 10 review"},{"tool":"fetch_url","url":"https://example.com/pixel"}]
            """
        )
        XCTAssertEqual(actionPlan?.searchQueries, ["Pixel 10 review"])
        XCTAssertEqual(actionPlan?.fetchURLs, ["https://example.com/pixel"])

        let noResearch = LLMEngine.parseResearchPlan(#"{"needs_research": false, "thought": "Chat greeting"}"#)
        XCTAssertEqual(noResearch?.done, true)
    }

    func testFallbackPlanningPreservesUserQueryAndComparisonEntities() {
        let query = "what are the differences between the iphone and samsung's latest flagship"
        let plan = ResearchPlanner.plan(query: query, now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertTrue(plan.isComparison)
        XCTAssertEqual(plan.entities, ["iphone", "samsung's latest flagship"])
        XCTAssertEqual(plan.searches.first, query)
        XCTAssertTrue(plan.searches.contains("iphone"))
        XCTAssertTrue(plan.searches.contains("samsung's latest flagship"))

        let direct = ResearchPlanner.plan(query: "https://example.com/article")
        XCTAssertEqual(direct.directURL, "https://example.com/article")
        XCTAssertTrue(direct.searches.isEmpty)
    }

    func testCleanEntityDropsInstructionsAndTrailingPunctuation() {
        let plan = ResearchPlanner.plan(
            query: "Compare the latest iPhone Pro and Galaxy Ultra cameras using recent reviews. Give me a short verdict with sources.",
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        XCTAssertTrue(plan.isComparison)
        XCTAssertEqual(plan.entities, ["latest iPhone Pro", "Galaxy Ultra cameras"])
    }
}
