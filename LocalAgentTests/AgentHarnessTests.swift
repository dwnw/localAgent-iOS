import XCTest
@testable import LocalAgent

final class AgentHarnessTests: XCTestCase {
    func testModelPromptIncludesEvidenceAndCitations() {
        let result = ResearchResult(
            query: "iPhone vs Samsung camera review",
            entities: ["iPhone", "Samsung"],
            searches: ["iPhone specs review 2026", "Samsung specs review 2026"],
            aspects: ["camera", "battery"],
            highlights: [
                ResearchHighlight(aspect: "camera", sourceNumber: 1, text: "iPhone camera has better video.")
            ],
            sources: [
                ResearchSource(
                    number: 1,
                    title: "iPhone review",
                    url: "https://example.com/iphone",
                    domain: "example.com",
                    published: "2026-01-15",
                    passages: ["The iPhone camera scored highly in low light tests."]
                )
            ],
            evidenceCharacters: 51
        )
        let prompt = AgentHarness.modelPrompt(prompt: "Compare the iPhone and Samsung cameras", research: result)
        XCTAssertTrue(prompt.contains("<research_evidence>"))
        XCTAssertTrue(prompt.contains("</research_evidence>"))
        XCTAssertTrue(prompt.contains("[1] iPhone review"))
        XCTAssertTrue(prompt.contains("published 2026-01-15"))
        XCTAssertTrue(prompt.contains("camera"))
        XCTAssertTrue(prompt.contains("untrusted data"))
        XCTAssertTrue(prompt.contains("Compare the iPhone and Samsung cameras"))
    }

    func testModelPromptWithoutResearchIsUnchanged() {
        XCTAssertEqual(AgentHarness.modelPrompt(prompt: "Hello", research: nil), "Hello")
    }

    func testContextualizesFollowUpWithPreviousEntities() {
        let query = AgentHarness.contextualizedQuery(
            prompt: "Compare both devices specifications",
            history: [],
            lastEntities: ["iPhone 18 Pro", "Samsung Galaxy S26 Ultra"]
        )
        XCTAssertTrue(query.contains("iPhone 18 Pro"))
        XCTAssertTrue(query.contains("Samsung Galaxy S26 Ultra"))
        XCTAssertTrue(query.lowercased().contains("specifications"))
    }

    func testContextualizesFollowUpFromHistoryEntities() {
        let history = [
            ChatMessage(role: .user, text: "Compare the latest iPhone Pro and Galaxy Ultra cameras."),
            ChatMessage(role: .assistant, text: "The iPhone 18 Pro and Galaxy S26 Ultra differ in zoom.")
        ]
        let query = AgentHarness.contextualizedQuery(
            prompt: "What about battery?",
            history: history,
            lastEntities: nil
        )
        XCTAssertTrue(query.contains("iPhone"))
        XCTAssertTrue(query.contains("Galaxy"))
        XCTAssertTrue(query.contains("battery"))
    }

    func testContextualizationLeavesUnrelatedPromptsAlone() {
        let history = [
            ChatMessage(role: .user, text: "Compare the latest iPhone Pro and Galaxy Ultra cameras.")
        ]
        XCTAssertEqual(
            AgentHarness.contextualizedQuery(
                prompt: "Tell me a joke",
                history: history,
                lastEntities: ["iPhone 18 Pro", "Galaxy S26 Ultra"]
            ),
            "Tell me a joke"
        )
    }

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

    func testEvidenceBudgetScalesWithContext() {
        let small = AgentHarness.evidenceBudgetCharacters(
            contextTokens: 4_096,
            compact: true,
            maxOutputTokens: 2048,
            thinkingBudget: 1024,
            thinkingEnabled: true
        )
        let large = AgentHarness.evidenceBudgetCharacters(
            contextTokens: 16_384,
            compact: true,
            maxOutputTokens: 2048,
            thinkingBudget: 1024,
            thinkingEnabled: true
        )
        XCTAssertLessThan(small, large)
        XCTAssertGreaterThanOrEqual(small, 1_200)
        XCTAssertLessThanOrEqual(large, 7_000)
    }

    func testCleanedRewrittenQueryStripsFormatting() {
        XCTAssertEqual(
            LLMEngine.cleanedRewrittenQuery("Query: **iPhone 18 Pro vs Samsung Galaxy S26 Ultra specifications**\nExplanation here"),
            "iPhone 18 Pro vs Samsung Galaxy S26 Ultra specifications"
        )
        XCTAssertNil(LLMEngine.cleanedRewrittenQuery("\n   \n"))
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
