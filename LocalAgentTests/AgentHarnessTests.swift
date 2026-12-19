import XCTest
@testable import LocalAgent

final class AgentHarnessTests: XCTestCase {
    func testRoutesFactualPromptsToResearch() {
        XCTAssertTrue(AgentHarness.shouldResearch("what are the differences between the iphone and samsung's latest flagship"))
        XCTAssertTrue(AgentHarness.shouldResearch("https://example.com/article"))
        XCTAssertTrue(AgentHarness.shouldResearch("latest news on Mars"))
        XCTAssertTrue(AgentHarness.shouldResearch("is the iPhone 17 Pro worth it?"))
        XCTAssertTrue(AgentHarness.shouldResearch("who is the CEO of OpenAI?"))
        XCTAssertTrue(AgentHarness.shouldResearch("iPhone vs Samsung camera review"))
    }

    func testSkipsCasualAndNonResearchPrompts() {
        XCTAssertFalse(AgentHarness.shouldResearch("hello"))
        XCTAssertFalse(AgentHarness.shouldResearch("thanks!"))
        XCTAssertFalse(AgentHarness.shouldResearch("write a poem about the sea"))
        XCTAssertFalse(AgentHarness.shouldResearch("fix this code"))
        XCTAssertFalse(AgentHarness.shouldResearch("explain recursion"))
        XCTAssertFalse(AgentHarness.shouldResearch("what is 2 + 2"))
    }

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
        let history = [
            ChatMessage(role: .user, text: "Compare the latest iPhone Pro and Galaxy Ultra cameras using recent reviews.")
        ]
        let query = AgentHarness.contextualizedQuery(
            prompt: "Compare both devices specifications",
            history: history,
            lastEntities: ["iPhone 18 Pro", "Samsung Galaxy S26 Ultra"]
        )
        XCTAssertEqual(query, "iPhone 18 Pro vs Samsung Galaxy S26 Ultra specifications specs review")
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

    func testFollowUpRouterUsesConversationContext() {
        let history = [
            ChatMessage(role: .user, text: "Compare iPhone and Samsung cameras")
        ]
        XCTAssertTrue(AgentHarness.shouldResearch(
            "Is it better?",
            history: history,
            lastEntities: ["iPhone 18 Pro", "Galaxy S26 Ultra"]
        ))
        XCTAssertTrue(AgentHarness.shouldResearch(
            "What about the battery?",
            history: history,
            lastEntities: ["iPhone 18 Pro", "Galaxy S26 Ultra"]
        ))
        XCTAssertFalse(AgentHarness.shouldResearch(
            "Tell me a joke",
            history: history,
            lastEntities: ["iPhone 18 Pro", "Galaxy S26 Ultra"]
        ))
    }

    func testCitationVerificationReportsValidInvalidAndMissingCitations() {
        let research = ResearchResult(
            query: "test",
            entities: [],
            searches: [],
            aspects: [],
            highlights: [],
            sources: [
                ResearchSource(number: 1, title: "A", url: "https://a.example.com", domain: "a.example.com", published: nil, passages: ["Alpha"]),
                ResearchSource(number: 2, title: "B", url: "https://b.example.com", domain: "b.example.com", published: nil, passages: ["Beta"])
            ],
            evidenceCharacters: 10
        )
        let valid = AgentHarness.verifyCitations(in: "Camera is great [1][2].", research: research)
        XCTAssertTrue(valid.isValid)
        XCTAssertEqual(valid.citedNumbers, [1, 2])
        XCTAssertNil(valid.warningMessage)

        let invalid = AgentHarness.verifyCitations(in: "Camera is great [3].", research: research)
        XCTAssertFalse(invalid.isValid)
        XCTAssertEqual(invalid.invalidNumbers, [3])
        XCTAssertTrue(invalid.warningMessage?.contains("[3]") ?? false)

        let missing = AgentHarness.verifyCitations(in: "Camera is great.", research: research)
        XCTAssertFalse(missing.isValid)
        XCTAssertTrue(missing.hasCitations == false)
        XCTAssertNotNil(missing.warningMessage)

        let noResearch = AgentHarness.verifyCitations(in: "Hello", research: nil)
        XCTAssertTrue(noResearch.isValid)
    }

    func testAnswerVerificationChecksAspectsNumbersAndCitations() {
        let research = ResearchResult(
            query: "iPhone 18 Pro vs Galaxy S26 Ultra camera battery",
            entities: ["iPhone 18 Pro", "Galaxy S26 Ultra"],
            searches: [],
            aspects: ["camera", "battery"],
            requestedAspects: ["camera", "battery"],
            highlights: [],
            sources: [
                ResearchSource(
                    number: 1,
                    title: "Review",
                    url: "https://example.com/review",
                    domain: "example.com",
                    published: nil,
                    passages: ["The iPhone 18 Pro has a 48MP camera and 36 hours of battery life."]
                )
            ],
            evidenceCharacters: 72
        )
        let good = AgentHarness.verifyAnswer(
            "The iPhone 18 Pro has a 48MP camera [1] and 36 hours of battery life [1].",
            research: research
        )
        XCTAssertTrue(good.isValid)
        XCTAssertTrue(good.missingAspects.isEmpty)
        XCTAssertTrue(good.unsupportedNumbers.isEmpty)

        let badNumber = AgentHarness.verifyAnswer(
            "The iPhone 18 Pro has a 999MP camera [1] and 36 hours of battery life [1].",
            research: research
        )
        XCTAssertTrue(badNumber.needsRepair)
        XCTAssertEqual(badNumber.unsupportedNumbers, ["999"])

        let missingAspect = AgentHarness.verifyAnswer(
            "The iPhone 18 Pro has a 48MP camera [1].",
            research: research
        )
        XCTAssertTrue(missingAspect.needsRepair)
        XCTAssertEqual(missingAspect.missingAspects, ["battery"])

        let badCitation = AgentHarness.verifyAnswer(
            "The iPhone 18 Pro has a 48MP camera [2] and 36 hours of battery life [2].",
            research: research
        )
        XCTAssertTrue(badCitation.needsRepair)
        XCTAssertEqual(badCitation.citations.invalidNumbers, [2])

        let vague = AgentHarness.verifyAnswer(
            "The iPhone has significantly better battery while Samsung wins on AI features [1].",
            research: research
        )
        XCTAssertTrue(vague.needsRepair)
        XCTAssertTrue(vague.missingAspects.contains("battery"))
    }

    func testSpecsQueryPlanningAndQuantitativeAspectDetection() {
        let plan = ResearchPlanner.plan(
            query: "Compare the latest iPhone and Samsung raw specs including battery mAh and display size",
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        XCTAssertTrue(plan.isComparison)
        XCTAssertTrue(plan.requestedAspects.contains("specs"))
        XCTAssertTrue(plan.searches.contains { $0.contains("official specifications battery mAh display size chipset") })
        XCTAssertTrue(ResearchPlanner.hasQuantitativeEvidence(
            for: "battery",
            in: "The Galaxy S26 Ultra has a 5000 mAh battery."
        ))
        XCTAssertFalse(ResearchPlanner.hasQuantitativeEvidence(
            for: "battery",
            in: "The iPhone has significantly better battery life."
        ))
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
        XCTAssertLessThanOrEqual(large, 5_500)
    }

    func testResearchPlanParsing() {
        let raw = """
        ```json
        {"thought": "Need official specs pages", "search_queries": ["iPhone 18 Pro specs GSMArena"], "fetch_urls": ["https://www.apple.com/iphone-18-pro/specs/"], "done": false}
        ```
        """
        let plan = LLMEngine.parseResearchPlan(raw)
        XCTAssertEqual(plan?.thought, "Need official specs pages")
        XCTAssertEqual(plan?.searchQueries, ["iPhone 18 Pro specs GSMArena"])
        XCTAssertEqual(plan?.fetchURLs, ["https://www.apple.com/iphone-18-pro/specs/"])
        XCTAssertEqual(plan?.done, false)

        XCTAssertNil(LLMEngine.parseResearchPlan("no json here"))
    }

    func testCleanedRewrittenQueryStripsFormatting() {
        XCTAssertEqual(
            LLMEngine.cleanedRewrittenQuery("Query: **iPhone 18 Pro vs Samsung Galaxy S26 Ultra specifications**\nExplanation here"),
            "iPhone 18 Pro vs Samsung Galaxy S26 Ultra specifications"
        )
        XCTAssertNil(LLMEngine.cleanedRewrittenQuery("\n   \n"))
    }

    func testCleanEntityDropsInstructionsAndTrailingAspects() {
        let plan = ResearchPlanner.plan(
            query: "Compare the latest iPhone Pro and Galaxy Ultra cameras using recent reviews. Give me a short verdict with sources.",
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        XCTAssertTrue(plan.isComparison)
        XCTAssertEqual(plan.entities, ["latest iPhone Pro", "Galaxy Ultra"])
    }
}
