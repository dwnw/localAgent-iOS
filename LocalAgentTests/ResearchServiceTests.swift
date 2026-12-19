import XCTest
@testable import LocalAgent

private actor ObservationLog {
    private var observations: [ResearchObservation] = []

    func append(_ observation: ResearchObservation) {
        observations.append(observation)
    }

    func snapshot() -> [ResearchObservation] {
        observations
    }
}

final class ResearchServiceTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    private var fixedYear: String {
        String(Calendar(identifier: .gregorian).component(.year, from: fixedNow))
    }

    func testFallbackPlansComparisonQueries() {
        let query = "what are the differences between the iphone and samsung's latest flagship"
        let plan = ResearchPlanner.plan(query: query, now: fixedNow)
        XCTAssertTrue(plan.isComparison)
        XCTAssertEqual(plan.entities, ["iphone", "samsung's latest flagship"])
        XCTAssertEqual(plan.searches.first, query)
        XCTAssertTrue(plan.searches.contains("iphone"))
        XCTAssertTrue(plan.searches.contains("samsung's latest flagship"))
    }

    func testFallbackPlansCompareAndVsQueries() {
        let compare = ResearchPlanner.plan(query: "Compare the iPhone 17 Pro and Galaxy S26 Ultra", now: fixedNow)
        XCTAssertTrue(compare.isComparison)
        XCTAssertEqual(compare.entities, ["iPhone 17 Pro", "Galaxy S26 Ultra"])

        let versus = ResearchPlanner.plan(query: "Pixel 10 vs iPhone 17", now: fixedNow)
        XCTAssertTrue(versus.isComparison)
        XCTAssertEqual(versus.entities, ["Pixel 10", "iPhone 17"])
    }

    func testFallbackPlansRegularAndDirectURLQueries() {
        let regular = ResearchPlanner.plan(query: "latest Mars rover news", now: fixedNow)
        XCTAssertFalse(regular.isComparison)
        XCTAssertEqual(regular.searches, ["latest Mars rover news"])

        let direct = ResearchPlanner.plan(query: "https://example.com/article", now: fixedNow)
        XCTAssertEqual(direct.directURL, "https://example.com/article")
        XCTAssertTrue(direct.searches.isEmpty)
    }

    func testEvidenceSelectionPrefersRelevantPassages() {
        let plan = ResearchPlanner.plan(query: "iPhone vs Samsung camera battery review", now: fixedNow)
        let text = """
        Welcome to our site. Subscribe to the newsletter for updates about everything.
        The iPhone 17 Pro has a 48MP camera and excellent battery life in our testing.
        Samsung Galaxy S26 Ultra offers a 200MP camera and a larger battery with faster charging.
        Cookie policy and privacy notice for all visitors of this website.
        """
        let passages = ResearchEvidence.selectPassages(from: text, plan: plan, maxPassages: 2)
        XCTAssertFalse(passages.isEmpty)
        let joined = passages.joined(separator: "\n")
        XCTAssertTrue(joined.contains("camera"))
        XCTAssertFalse(joined.contains("Cookie policy"))

        let focused = ResearchEvidence.selectPassages(
            from: text,
            terms: ResearchPlanner.tokenize("iPhone Samsung camera battery"),
            focusTerms: ResearchPlanner.tokenize("battery capacity"),
            maxPassages: 2
        )
        XCTAssertFalse(focused.isEmpty)
        XCTAssertFalse(focused.joined(separator: "\n").contains("Cookie policy"))
    }

    func testResearchPipelineUsesMultipleSourcesAndSnippetFallback() async throws {
        let config = ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
        let search: ResearchService.SearchOperation = { query, _ in
            let lower = query.lowercased()
            if lower.contains("vs") {
                return [
                    SearchResult(
                        title: "iPhone vs Samsung comparison",
                        url: "https://example.net/compare",
                        snippet: "Our comparison covers the iPhone camera and Samsung battery."
                    )
                ]
            }
            if lower.contains("iphone") {
                return [
                    SearchResult(
                        title: "iPhone review",
                        url: "https://example.com/iphone",
                        snippet: "iPhone camera and battery review."
                    )
                ]
            }
            if lower.contains("samsung") {
                return [
                    SearchResult(
                        title: "Samsung review",
                        url: "https://example.org/samsung",
                        snippet: "Samsung camera and battery review."
                    )
                ]
            }
            return []
        }
        let fetch: ResearchService.FetchOperation = { url, _ in
            guard let parsed = URL(string: url) else { throw PageFetchError.invalidURL }
            if url.contains("iphone") {
                return FetchedPage(
                    title: "iPhone review",
                    url: parsed,
                    text: """
                    Intro boilerplate.
                    The iPhone 17 Pro has an excellent camera and all-day battery in reviews.
                    """,
                    contentType: "text/html",
                    truncated: false
                )
            }
            if url.contains("samsung") {
                return FetchedPage(
                    title: "Samsung review",
                    url: parsed,
                    text: """
                    Advertisement.
                    The Samsung Galaxy S26 Ultra has a sharp display and strong zoom camera.
                    """,
                    contentType: "text/html",
                    truncated: false
                )
            }
            throw PageFetchError.httpStatus(500)
        }

        let service = ResearchService(config: config, search: search, fetch: fetch, cache: nil)
        let result = try await service.run(
            query: "iPhone vs Samsung latest flagship review",
            maxSources: 4,
            now: fixedNow
        )
        XCTAssertGreaterThanOrEqual(result.sources.count, 2)
        XCTAssertTrue(result.sources.contains { $0.url == "https://example.com/iphone" })
        XCTAssertTrue(result.sources.contains { $0.url == "https://example.org/samsung" })
        XCTAssertEqual(result.sources.map(\.number), Array(1...result.sources.count))
        XCTAssertTrue(result.sources.allSatisfy { !$0.passages.isEmpty })
        XCTAssertTrue(result.searches.count >= 3)
        XCTAssertGreaterThan(result.evidenceCharacters, 0)
    }

    func testDirectURLResearchFetchesThatPage() async throws {
        let config = ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
        let fetch: ResearchService.FetchOperation = { url, _ in
            guard let parsed = URL(string: url) else { throw PageFetchError.invalidURL }
            return FetchedPage(
                title: "Guide",
                url: parsed,
                text: "This guide explains how the device camera and battery perform in daily use.",
                contentType: "text/html",
                truncated: false
            )
        }
        let search: ResearchService.SearchOperation = { _, _ -> [SearchResult] in
            throw ResearchError.noResults
        }
        let service = ResearchService(config: config, search: search, fetch: fetch, cache: nil)
        let result = try await service.run(query: "https://example.com/guide", maxSources: 2, now: fixedNow)
        XCTAssertEqual(result.sources.count, 1)
        XCTAssertEqual(result.sources.first?.url, "https://example.com/guide")
        XCTAssertFalse(result.sources.first?.passages.isEmpty ?? true)
    }

    func testFallbackDetectsComparisonPatterns() {
        let better = ResearchPlanner.plan(query: "Is Pixel 10 better than iPhone 17?", now: fixedNow)
        XCTAssertTrue(better.isComparison)
        XCTAssertEqual(better.entities, ["Pixel 10", "iPhone 17"])

        let choose = ResearchPlanner.plan(query: "Why choose iPhone over Samsung?", now: fixedNow)
        XCTAssertTrue(choose.isComparison)
        XCTAssertEqual(choose.entities, ["iPhone", "Samsung"])

        let upgrade = ResearchPlanner.plan(query: "upgrade from iPhone 14 to iPhone 17", now: fixedNow)
        XCTAssertTrue(upgrade.isComparison)
        XCTAssertEqual(upgrade.entities, ["iPhone 14", "iPhone 17"])
    }

    func testModelPlannerDrivesRoundsUsingObservationFeedback() async throws {
        let config = ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
        let search: ResearchService.SearchOperation = { query, _ in
            if query.lowercased().contains("battery capacity") {
                return [
                    SearchResult(
                        title: "iPhone 18 Pro battery details",
                        url: "https://specs.example.com/battery",
                        snippet: "Battery capacity is 4200 mAh."
                    )
                ]
            }
            return [
                SearchResult(
                    title: "iPhone 18 Pro review",
                    url: "https://review.example.com/iphone",
                    snippet: "Review of iPhone 18 Pro display and camera."
                )
            ]
        }
        let fetch: ResearchService.FetchOperation = { url, _ in
            guard let parsed = URL(string: url) else { throw PageFetchError.invalidURL }
            if url.contains("battery") {
                return FetchedPage(
                    title: "Battery specs",
                    url: parsed,
                    text: "The iPhone 18 Pro has a 4200 mAh battery and 6.3-inch display.",
                    contentType: "text/html",
                    truncated: false
                )
            }
            return FetchedPage(
                title: "iPhone 18 Pro review",
                url: parsed,
                text: "The iPhone 18 Pro has a bright display and a capable camera in our review.",
                contentType: "text/html",
                truncated: false
            )
        }
        let log = ObservationLog()
        let planner: @Sendable (ResearchObservation) async -> ResearchPlanStep? = { observation in
            await log.append(observation)
            if observation.round == 0 {
                return ResearchPlanStep(
                    thought: "Start with a review",
                    searchQueries: ["iPhone 18 Pro review"],
                    fetchURLs: [],
                    done: false,
                    focus: ["display", "battery capacity"],
                    entities: ["iPhone 18 Pro"]
                )
            }
            if observation.round == 1 {
                return ResearchPlanStep(
                    thought: "Battery detail is still missing",
                    searchQueries: ["iPhone 18 Pro battery capacity"],
                    fetchURLs: [],
                    done: false,
                    focus: ["display", "battery capacity"],
                    missing: ["battery capacity"],
                    notes: ["Review covered display and camera."]
                )
            }
            return ResearchPlanStep(thought: "Enough evidence", done: true)
        }
        let service = ResearchService(config: config, search: search, fetch: fetch, cache: nil)
        let result = try await service.run(
            request: ResearchRequest(
                question: "What is the iPhone 18 Pro display and battery capacity?",
                conversationContext: "User: I am comparing the iPhone 18 Pro and Galaxy S26 Ultra.",
                fallbackQuery: "iPhone 18 Pro display battery capacity",
                maxSources: 3,
                now: fixedNow
            ),
            planner: planner
        )

        let observations = await log.snapshot()
        XCTAssertEqual(observations.count, 3)
        XCTAssertEqual(observations[0].conversationContext, "User: I am comparing the iPhone 18 Pro and Galaxy S26 Ultra.")
        XCTAssertTrue(observations[1].sourceSummaries.joined().contains("https://review.example.com/iphone"))
        XCTAssertTrue(observations[1].searches.contains("iPhone 18 Pro review"))
        XCTAssertTrue(observations[2].modelNotes.contains("Review covered display and camera."))
        XCTAssertEqual(observations[2].missing, ["battery capacity"])
        XCTAssertTrue(result.searches.contains("iPhone 18 Pro review"))
        XCTAssertTrue(result.searches.contains("iPhone 18 Pro battery capacity"))
        XCTAssertTrue(result.sources.contains { $0.url == "https://specs.example.com/battery" })
        XCTAssertEqual(result.entities, ["iPhone 18 Pro"])
        XCTAssertTrue(result.aspects.contains("display"))
        XCTAssertTrue(result.aspects.contains("battery capacity"))
        XCTAssertTrue(result.trace.contains { $0.phase == "thought" && $0.detail.contains("Start with a review") })
        XCTAssertTrue(result.trace.contains { $0.phase == "thought" && $0.detail.contains("Battery detail is still missing") })
        XCTAssertTrue(result.trace.contains { $0.tool == "fetch_url" && $0.url == "https://review.example.com/iphone" })
        XCTAssertTrue(result.trace.contains { $0.phase == "agent-finish" && $0.detail.contains("sufficient") })
        XCTAssertTrue(result.highlights.contains { $0.aspect == "battery capacity" })
    }

    func testAutoModePlannerCanDeclineResearch() async {
        let config = ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
        let search: ResearchService.SearchOperation = { _, _ in [] }
        let fetch: ResearchService.FetchOperation = { _, _ in throw PageFetchError.invalidURL }
        let planner: @Sendable (ResearchObservation) async -> ResearchPlanStep? = { _ in
            ResearchPlanStep(thought: "Simple conversation", done: true)
        }
        let service = ResearchService(config: config, search: search, fetch: fetch, cache: nil)
        do {
            _ = try await service.run(
                request: ResearchRequest(question: "hello", maxSources: 2, now: fixedNow, autoMode: true),
                planner: planner
            )
            XCTFail("Expected ResearchError.notNeeded")
        } catch let error as ResearchError {
            if case .notNeeded = error {
                // Expected.
            } else {
                XCTFail("Unexpected research error: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // Without a model planner in auto mode, research is deferred to the chat agent's tools.
        do {
            _ = try await service.run(
                request: ResearchRequest(question: "hello", maxSources: 2, now: fixedNow, autoMode: true)
            )
            XCTFail("Expected ResearchError.notNeeded")
        } catch let error as ResearchError {
            if case .notNeeded = error {
                // Expected.
            } else {
                XCTFail("Unexpected research error: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testRecencyBoostsNewerSources() async throws {
        let config = ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
        let year = fixedYear
        let search: ResearchService.SearchOperation = { _, _ in
            [
                SearchResult(
                    title: "Laptop review 2019",
                    url: "https://old.example.com/review",
                    snippet: "Laptop review with performance and battery details."
                ),
                SearchResult(
                    title: "Laptop review \(year)",
                    url: "https://new.example.org/review",
                    snippet: "Laptop review with performance and battery details."
                )
            ]
        }
        let fetch: ResearchService.FetchOperation = { url, _ in
            guard let parsed = URL(string: url) else { throw PageFetchError.invalidURL }
            return FetchedPage(
                title: "Laptop review",
                url: parsed,
                text: "The laptop has strong performance and long battery life in our tests.",
                contentType: "text/html",
                truncated: false
            )
        }
        let service = ResearchService(config: config, search: search, fetch: fetch, cache: nil)
        let result = try await service.run(query: "laptop review", maxSources: 2, now: fixedNow)
        XCTAssertEqual(result.sources.first?.url, "https://new.example.org/review")
    }

    func testDuplicateFetchedPagesAreSkipped() async throws {
        let config = ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
        let duplicateText = String(
            repeating: "The phone has an excellent camera, fast performance, and a bright display in our review. ",
            count: 20
        )
        let search: ResearchService.SearchOperation = { _, _ in
            [
                SearchResult(title: "Phone review alpha", url: "https://alpha.example.com/phone", snippet: "Phone camera review."),
                SearchResult(title: "Phone review beta", url: "https://beta.example.org/phone", snippet: "Phone battery review."),
                SearchResult(title: "Phone review gamma", url: "https://gamma.example.net/phone", snippet: "Phone specs review.")
            ]
        }
        let fetch: ResearchService.FetchOperation = { url, _ in
            guard let parsed = URL(string: url) else { throw PageFetchError.invalidURL }
            let text = url.contains("gamma")
                ? "The gamma device stands out for its compact design, wireless charging, and low price."
                : duplicateText
            return FetchedPage(
                title: parsed.host ?? "Phone",
                url: parsed,
                text: text,
                contentType: "text/html",
                truncated: false
            )
        }
        let service = ResearchService(config: config, search: search, fetch: fetch, cache: nil)
        let result = try await service.run(query: "phone review camera battery", maxSources: 3, now: fixedNow)
        let urls = Set(result.sources.map(\.url))
        XCTAssertFalse(urls.contains("https://alpha.example.com/phone") && urls.contains("https://beta.example.org/phone"))
        XCTAssertTrue(urls.contains("https://gamma.example.net/phone"))
    }

    func testModelPlannerDrivesFollowUpRoundAndDirectFetch() async throws {
        let config = ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
        let search: ResearchService.SearchOperation = { query, _ in
            if query.lowercased().contains("gsmarena") {
                return [
                    SearchResult(
                        title: "iPhone 18 Pro specs GSMArena",
                        url: "https://gsmarena.example.com/iphone",
                        snippet: "Full specifications with 6.3-inch display and battery capacity."
                    )
                ]
            }
            return [
                SearchResult(
                    title: "iPhone 18 Pro review",
                    url: "https://a.example.com/iphone",
                    snippet: "iPhone 18 Pro camera and battery review."
                ),
                SearchResult(
                    title: "Galaxy S26 Ultra review",
                    url: "https://b.example.org/samsung",
                    snippet: "Galaxy S26 Ultra camera and battery review."
                )
            ]
        }
        let fetch: ResearchService.FetchOperation = { url, _ in
            guard let parsed = URL(string: url) else { throw PageFetchError.invalidURL }
            if url.contains("official.example.com") {
                return FetchedPage(
                    title: "Official specifications",
                    url: parsed,
                    text: "Official Apple documentation lists iPhone 18 Pro display size 6.3 inches and battery 4000 mAh. Samsung Galaxy S26 Ultra display size 6.9 inches and battery 5000 mAh.",
                    contentType: "text/html",
                    truncated: false
                )
            }
            if url.contains("gsmarena.example.com") {
                return FetchedPage(
                    title: "GSMArena specs",
                    url: parsed,
                    text: "GSMArena hands-on notes for the iPhone 18 Pro include a 6.3-inch screen and 4000 mAh cell.",
                    contentType: "text/html",
                    truncated: false
                )
            }
            let text = url.contains("iphone")
                ? "The iPhone 18 Pro has a good camera and battery in our review."
                : "The Samsung Galaxy S26 Ultra has a good camera and battery in our review."
            return FetchedPage(
                title: parsed.host ?? "Review",
                url: parsed,
                text: text,
                contentType: "text/html",
                truncated: false
            )
        }
        let planner: @Sendable (ResearchObservation) async -> ResearchPlanStep? = { observation in
            if observation.sourceSummaries.contains(where: { $0.contains("https://official.example.com/iphone-18-pro/specs") }) {
                return ResearchPlanStep(thought: "Specs found", searchQueries: [], fetchURLs: [], done: true)
            }
            return ResearchPlanStep(
                thought: "Need official specs pages",
                searchQueries: ["iPhone 18 Pro specs GSMArena"],
                fetchURLs: ["https://official.example.com/iphone-18-pro/specs"],
                done: false,
                focus: ["battery"]
            )
        }
        let service = ResearchService(config: config, search: search, fetch: fetch, cache: nil)
        let result = try await service.run(
            query: "Compare iPhone 18 Pro and Galaxy S26 Ultra specifications",
            maxSources: 3,
            now: fixedNow,
            planner: planner
        )
        XCTAssertTrue(result.searches.contains("iPhone 18 Pro specs GSMArena"))
        XCTAssertTrue(result.sources.contains { $0.url == "https://official.example.com/iphone-18-pro/specs" })
        XCTAssertTrue(result.trace.contains { $0.phase == "thought" && $0.detail.contains("Need official specs pages") })
        XCTAssertTrue(result.trace.contains { $0.tool == "fetch_url" && $0.url == "https://official.example.com/iphone-18-pro/specs" })
        XCTAssertTrue(result.trace.contains { $0.phase == "agent-finish" && $0.detail.contains("sufficient") })
        XCTAssertTrue(result.highlights.contains { $0.aspect == "battery" })
    }

    func testFollowUpResearchContinuesFromPreviousSources() async throws {
        let config = ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
        let previous = ResearchResult(
            query: "iPhone 18 Pro vs Galaxy S26 Ultra",
            entities: ["iPhone 18 Pro", "Galaxy S26 Ultra"],
            searches: ["iPhone 18 Pro vs Galaxy S26 Ultra"],
            aspects: ["display"],
            requestedAspects: ["display"],
            highlights: [],
            sources: [
                ResearchSource(
                    number: 1,
                    title: "Existing review",
                    url: "https://existing.example.com/review",
                    domain: "existing.example.com",
                    published: nil,
                    passages: ["The iPhone 18 Pro has a bright display and a capable camera."]
                )
            ],
            evidenceCharacters: 65
        )
        let search: ResearchService.SearchOperation = { query, _ in
            guard query.lowercased().contains("battery") else { return [] }
            return [
                SearchResult(
                    title: "iPhone 18 Pro battery",
                    url: "https://new.example.com/battery",
                    snippet: "Battery capacity is 4200 mAh."
                )
            ]
        }
        let fetch: ResearchService.FetchOperation = { url, _ in
            guard let parsed = URL(string: url) else { throw PageFetchError.invalidURL }
            return FetchedPage(
                title: "Battery page",
                url: parsed,
                text: "The iPhone 18 Pro battery capacity is 4200 mAh and supports fast charging.",
                contentType: "text/html",
                truncated: false
            )
        }
        let log = ObservationLog()
        let planner: @Sendable (ResearchObservation) async -> ResearchPlanStep? = { observation in
            await log.append(observation)
            if observation.round == 0 {
                return ResearchPlanStep(
                    thought: "Fill the battery gap",
                    searchQueries: ["iPhone 18 Pro battery capacity"],
                    fetchURLs: [],
                    done: false,
                    focus: ["display", "battery capacity"],
                    entities: ["iPhone 18 Pro", "Galaxy S26 Ultra"]
                )
            }
            return ResearchPlanStep(thought: "Battery found", done: true)
        }
        let service = ResearchService(config: config, search: search, fetch: fetch, cache: nil)
        let result = try await service.run(
            request: ResearchRequest(
                question: "What about the battery?",
                conversationContext: "Previous research covered the display.",
                previousResearch: previous,
                maxSources: 2,
                now: fixedNow,
                autoMode: false,
                maxRounds: 2
            ),
            planner: planner
        )
        let observations = await log.snapshot()
        XCTAssertEqual(observations.count, 2)
        XCTAssertTrue(observations[0].sourceSummaries.joined().contains("https://existing.example.com/review"))
        XCTAssertTrue(observations[0].searches.contains("iPhone 18 Pro vs Galaxy S26 Ultra"))
        XCTAssertEqual(result.sources.count, 2)
        XCTAssertEqual(result.sources.map(\.number), [1, 2])
        XCTAssertEqual(result.sources[0].url, "https://existing.example.com/review")
        XCTAssertEqual(result.sources[1].url, "https://new.example.com/battery")
        XCTAssertTrue(result.searches.contains("iPhone 18 Pro battery capacity"))
    }

    func testFuzzyTokenMatchingHandlesWordForms() {
        XCTAssertTrue(ResearchPlanner.tokenMatches("specifications", "specs"))
        XCTAssertTrue(ResearchPlanner.tokenMatches("phones", "phone"))
        XCTAssertFalse(ResearchPlanner.tokenMatches("car", "card"))
        let matched = ResearchPlanner.matchedTerms(
            ["specifications"],
            in: ResearchPlanner.tokenize("Apple iPhone 16 Specs")
        )
        XCTAssertEqual(matched, ["specifications"])
    }

    func testEvidenceSelectionPrefersNumberDenseTableRows() {
        let text = """
        Display | 6.1-inch Super Retina XDR display | 2556-by-1179 resolution
        Chip | A18 chip | 6-core CPU
        Battery | Up to 22 hours video playback
        Messages via satellite7 | Find My via satellite7
        """
        let passages = ResearchEvidence.selectPassages(
            from: text,
            terms: ResearchPlanner.tokenize("iPhone 16 specifications"),
            maxPassages: 2
        )
        let joined = passages.joined(separator: "\n")
        XCTAssertTrue(joined.contains("Display"))
        XCTAssertFalse(joined.contains("Messages via satellite"))
    }

    func testThinEvidenceTriggersReadingUnreadCandidates() async throws {
        let config = ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
        let search: ResearchService.SearchOperation = { _, _ in
            [
                SearchResult(
                    title: "iPhone 16 specifications comparison tool",
                    url: "https://thin.example.com/tool",
                    snippet: "Compare devices."
                ),
                SearchResult(
                    title: "iPhone 16 specifications widget",
                    url: "https://thin2.example.com/page",
                    snippet: "Interactive widget."
                ),
                SearchResult(
                    title: "Apple support page",
                    url: "https://docs.example.com/iphone16",
                    snippet: "Technical details."
                )
            ]
        }
        let fetch: ResearchService.FetchOperation = { url, _ in
            guard let parsed = URL(string: url) else { throw PageFetchError.invalidURL }
            if url.contains("docs.example.com") {
                return FetchedPage(
                    title: "Apple support page",
                    url: parsed,
                    text: """
                    Display | 6.1-inch Super Retina XDR display | 2556-by-1179 resolution
                    Chip | A18 chip | 6-core CPU
                    Battery | Up to 22 hours video playback
                    Camera | 48MP Fusion camera | 12MP ultra wide
                    """,
                    contentType: "text/html",
                    truncated: false
                )
            }
            return FetchedPage(
                title: "Thin page",
                url: parsed,
                text: "Loading comparison widget. Please enable JavaScript to continue.",
                contentType: "text/html",
                truncated: false
            )
        }
        let planner: @Sendable (ResearchObservation) async -> ResearchPlanStep? = { observation in
            if observation.round == 0 {
                return ResearchPlanStep(
                    thought: "Search for specifications",
                    searchQueries: ["iPhone 16 specifications"],
                    done: false
                )
            }
            return ResearchPlanStep(thought: "Done", done: true)
        }
        let service = ResearchService(config: config, search: search, fetch: fetch, cache: nil)
        let result = try await service.run(
            request: ResearchRequest(
                question: "What are the iPhone 16 specifications?",
                maxSources: 2,
                evidenceBudgetCharacters: 4000,
                now: fixedNow,
                timeBudgetSeconds: 30
            ),
            planner: planner
        )
        XCTAssertTrue(result.sources.contains { $0.url == "https://docs.example.com/iphone16" })
        XCTAssertTrue(result.trace.contains { $0.phase == "agent-expand" })
    }

    func testFinalEvidenceAllocatesMoreBudgetToRichSource() async throws {
        let config = ToolRuntimeConfig(provider: .duckDuckGo, braveAPIKey: "", tavilyAPIKey: "")
        let search: ResearchService.SearchOperation = { _, _ in
            [
                SearchResult(
                    title: "iPhone 16 specifications",
                    url: "https://rich.example.com/specs",
                    snippet: "Full specifications."
                ),
                SearchResult(
                    title: "iPhone 16 comparison",
                    url: "https://thin.example.com/tool",
                    snippet: "Compare phones."
                )
            ]
        }
        let richRows = (1...8).map { index in
            "Section \(index) | Model \(index)00 value \(index * 100) mAh | \(index * 2).\(index)-inch display | \(index * 1000)-by-\(index * 500) resolution"
        }.joined(separator: "\n")
        let fetch: ResearchService.FetchOperation = { url, _ in
            guard let parsed = URL(string: url) else { throw PageFetchError.invalidURL }
            if url.contains("rich") {
                return FetchedPage(
                    title: "iPhone 16 specifications",
                    url: parsed,
                    text: richRows,
                    contentType: "text/html",
                    truncated: false
                )
            }
            return FetchedPage(
                title: "Thin page",
                url: parsed,
                text: "Enable JavaScript to use this comparison tool.",
                contentType: "text/html",
                truncated: false
            )
        }
        let service = ResearchService(config: config, search: search, fetch: fetch, cache: nil)
        let result = try await service.run(
            query: "iPhone 16 specifications",
            maxSources: 2,
            evidenceBudgetCharacters: 3000,
            now: fixedNow
        )
        let rich = result.sources.first { $0.url == "https://rich.example.com/specs" }
        let thin = result.sources.first { $0.url == "https://thin.example.com/tool" }
        XCTAssertNotNil(rich)
        XCTAssertGreaterThan(rich?.passages.count ?? 0, thin?.passages.count ?? 0)
        let totalChars = result.sources.flatMap(\.passages).reduce(0) { $0 + $1.count }
        XCTAssertLessThanOrEqual(totalChars, Int(Double(3000) * 0.78) + 50)
    }

    func testReadableTextPreservesTablesBeyondTruncation() {
        let filler = String(repeating: "Long navigation paragraph text. ", count: 120)
        let html = """
        <html><body><div>\(filler)</div><table><tr><td>Display</td><td>6.1-inch OLED</td></tr><tr><td>Battery</td><td>4200 mAh</td></tr></table></body></html>
        """
        let result = HTMLText.extractReadableText(from: html, maxLength: 400)
        XCTAssertTrue(result.text.contains("6.1-inch OLED"))
        XCTAssertTrue(result.text.contains("4200 mAh"))
    }

    func testResearchCacheRespectsTTL() async {
        let cache = ResearchCache()
        let start = Date(timeIntervalSince1970: 1_000)
        let result = SearchResult(title: "Result", url: "https://example.com", snippet: "Snippet")
        await cache.storeSearch([result], for: "Swift news", maxResults: 5, now: start)
        let hit = await cache.searchResults(for: "swift news", maxResults: 5, now: start.addingTimeInterval(60))
        XCTAssertEqual(hit?.first?.url, "https://example.com")
        let expired = await cache.searchResults(for: "swift news", maxResults: 5, now: start.addingTimeInterval(700))
        XCTAssertNil(expired)
    }
}
