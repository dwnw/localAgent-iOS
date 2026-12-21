import XCTest
@testable import LocalAgent

final class WebToolsTests: XCTestCase {
    override func tearDown() {
        WebFetchMockURLProtocol.handler = nil
        super.tearDown()
    }

    private func mockSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebFetchMockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    func testPageFetcherFetchesMarkdownWithInjectedResolver() async throws {
        WebFetchMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
            let html = """
            <html><head><title>Article</title></head><body>
            <nav>Menu</nav>
            <article><h1>Title</h1><p>Hello <a href="https://example.com">world</a></p>
            <table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table></article>
            <footer>Foot</footer>
            </body></html>
            """
            return (response, Data(html.utf8))
        }
        let page = try await PageFetcher.fetch(
            urlString: "https://example.com/article",
            maxChars: 4000,
            format: .markdown,
            session: mockSession(),
            resolveHost: { host in
                XCTAssertEqual(host, "example.com")
                return ["93.184.216.34"]
            }
        )
        XCTAssertEqual(page.title, "Article")
        XCTAssertEqual(page.contentType, "text/html")
        XCTAssertTrue(page.text.contains("# Title"))
        XCTAssertTrue(page.text.contains("[world](https://example.com)"))
        XCTAssertTrue(page.text.contains("| A | B |"))
        XCTAssertFalse(page.text.contains("Menu"))
        XCTAssertFalse(page.text.contains("Foot"))
    }

    func testPageFetcherPassesFocusQueryToComparisonExtraction() async throws {
        WebFetchMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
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
                <div data-type="features"><div data-store-value="">Camera</div></div>
                <div class="cell-item"><div data-store-value="">48MP</div></div>
                <div class="cell-item"><div data-store-value="">48MP</div></div>
                <div class="cell-item"><div data-store-value="">48MP</div></div>
              </div>
            </div>
            """
            return (response, Data(html.utf8))
        }
        let page = try await PageFetcher.fetch(
            urlString: "https://www.apple.com/iphone/compare/?modelList=iphone-15,iphone-16",
            maxChars: 4000,
            format: .markdown,
            focusQuery: "Compare the iPhone 15 and iPhone 16 base models",
            session: mockSession(),
            resolveHost: { _ in ["93.184.216.34"] }
        )
        XCTAssertTrue(page.text.contains("| Feature | iPhone 15 | iPhone 16 |"))
        XCTAssertTrue(page.text.contains("| Processor: Chip | A16 | A18 |"))
        XCTAssertFalse(page.text.contains("iPhone 17"))
    }

    func testPageFetcherBlocksHostResolvingToPrivateAddress() async {
        WebFetchMockURLProtocol.handler = { _ in
            XCTFail("Network request should not run for a blocked host")
            throw URLError(.badServerResponse)
        }
        do {
            _ = try await PageFetcher.fetch(
                urlString: "https://example.com/",
                session: mockSession(),
                resolveHost: { _ in ["127.0.0.1"] }
            )
            XCTFail("Expected blockedURL")
        } catch let error as PageFetchError {
            guard case .blockedURL = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPageFetcherRejectsUnresolvedHost() async {
        do {
            _ = try await PageFetcher.fetch(
                urlString: "https://example.com/",
                session: mockSession(),
                resolveHost: { _ in [] }
            )
            XCTFail("Expected unresolvedHost")
        } catch let error as PageFetchError {
            guard case .unresolvedHost = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPageFetcherRejectsOversizedResponses() async {
        WebFetchMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/plain"]
            )!
            return (response, Data(count: PageFetcher.maximumBytes + 1))
        }
        do {
            _ = try await PageFetcher.fetch(
                urlString: "https://example.com/big",
                session: mockSession(),
                resolveHost: { _ in ["93.184.216.34"] }
            )
            XCTFail("Expected tooLarge")
        } catch let error as PageFetchError {
            guard case .tooLarge = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPageFetcherMapsHTTPStatusErrors() async {
        WebFetchMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 404,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/plain"]
            )!
            return (response, Data("missing".utf8))
        }
        do {
            _ = try await PageFetcher.fetch(
                urlString: "https://example.com/missing",
                session: mockSession(),
                resolveHost: { _ in ["93.184.216.34"] }
            )
            XCTFail("Expected httpStatus")
        } catch let error as PageFetchError {
            guard case .httpStatus(404) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

private final class WebFetchMockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
