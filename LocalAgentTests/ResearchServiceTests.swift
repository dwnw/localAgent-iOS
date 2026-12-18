import XCTest
@testable import LocalAgent

final class ResearchServiceTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    private var fixedYear: String {
        String(Calendar(identifier: .gregorian).component(.year, from: fixedNow))
    }

    func testPlansComparisonQueries() {
        let plan = ResearchPlanner.plan(
            query: "what are the differences between the iphone and samsung's latest flagship",
            now: fixedNow
        )
        XCTAssertTrue(plan.isComparison)
        XCTAssertEqual(plan.entities, ["iphone", "samsung's latest flagship"])
        XCTAssertTrue(plan.searches.contains { $0.contains("iphone") && $0.contains("specs review") })
        XCTAssertTrue(plan.searches.contains { $0.contains("samsung's latest flagship") && $0.contains("specs review") })
        XCTAssertTrue(plan.searches.contains { $0.contains("vs") && $0.contains("comparison review") })
        XCTAssertTrue(plan.searches.allSatisfy { $0.contains(fixedYear) || $0.contains("pros and cons") })
    }

    func testPlansCompareAndVsQueries() {
        let compare = ResearchPlanner.plan(query: "Compare the iPhone 17 Pro and Galaxy S26 Ultra", now: fixedNow)
        XCTAssertTrue(compare.isComparison)
        XCTAssertEqual(compare.entities, ["iPhone 17 Pro", "Galaxy S26 Ultra"])

        let versus = ResearchPlanner.plan(query: "Pixel 10 vs iPhone 17", now: fixedNow)
        XCTAssertTrue(versus.isComparison)
        XCTAssertEqual(versus.entities, ["Pixel 10", "iPhone 17"])
    }

    func testPlansRegularAndDirectURLQueries() {
        let regular = ResearchPlanner.plan(query: "latest Mars rover news", now: fixedNow)
        XCTAssertFalse(regular.isComparison)
        XCTAssertEqual(regular.searches.first, "latest Mars rover news")
        XCTAssertTrue(regular.searches.contains("latest Mars rover news \(fixedYear)"))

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

        let service = ResearchService(config: config, search: search, fetch: fetch)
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
        let service = ResearchService(config: config, search: search, fetch: fetch)
        let result = try await service.run(query: "https://example.com/guide", maxSources: 2, now: fixedNow)
        XCTAssertEqual(result.sources.count, 1)
        XCTAssertEqual(result.sources.first?.url, "https://example.com/guide")
        XCTAssertFalse(result.sources.first?.passages.isEmpty ?? true)
    }
}
