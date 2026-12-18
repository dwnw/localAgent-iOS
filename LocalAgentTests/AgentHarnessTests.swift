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

    func testCleanEntityDropsInstructionsAndTrailingAspects() {
        let plan = ResearchPlanner.plan(
            query: "Compare the latest iPhone Pro and Galaxy Ultra cameras using recent reviews. Give me a short verdict with sources.",
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        XCTAssertTrue(plan.isComparison)
        XCTAssertEqual(plan.entities, ["latest iPhone Pro", "Galaxy Ultra"])
    }
}
