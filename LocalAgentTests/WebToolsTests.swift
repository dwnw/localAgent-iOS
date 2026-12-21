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

    private func htmlResponse(url: URL, status: Int = 200, headers: [String: String] = ["Content-Type": "text/html; charset=utf-8"], body: String) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return (response, Data(body.utf8))
    }

    func testPageFetcherFetchesMarkdownWithInjectedResolver() async throws {
        WebFetchMockURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), PageFetcher.openCodeUserAgent)
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Accept"),
                "text/markdown;q=1.0, text/x-markdown;q=0.9, text/plain;q=0.8, text/html;q=0.7, */*;q=0.1"
            )
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en-US,en;q=0.9")
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
            XCTAssertFalse(request.httpShouldHandleCookies)
            let html = """
            <html><head><title>Article</title></head><body>
            <nav>Menu</nav>
            <article><h1>Title</h1><p>Hello <a href="https://example.com">world</a></p>
            <table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table></article>
            <footer>Foot</footer>
            </body></html>
            """
            return self.htmlResponse(url: request.url!, body: html)
        }
        let page = try await PageFetcher.fetch(
            urlString: "https://example.com/article",
            format: .markdown,
            session: mockSession(),
            resolveHost: { host in
                XCTAssertEqual(host, "example.com")
                return ["93.184.216.34"]
            }
        )
        XCTAssertEqual(page.title, "example.com")
        XCTAssertEqual(page.contentType, "text/html; charset=utf-8")
        XCTAssertEqual(
            page.text,
            "Menu\n\n# Title\n\nHello [world](https://example.com)\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nFoot"
        )
    }

    func testPageFetcherDefaultsToMarkdownAndSupportsTextAndHTML() async throws {
        let html = "<h1>Hello</h1><script>bad()</script><p>world <strong>wide</strong> <product-name>today</product-name></p><style>.bad {}</style>"
        WebFetchMockURLProtocol.handler = { request in
            self.htmlResponse(url: request.url!, body: html)
        }
        let resolver: @Sendable (String) async -> [String] = { _ in ["93.184.216.34"] }
        let markdown = try await PageFetcher.fetch(
            urlString: "https://example.com/page",
            session: mockSession(),
            resolveHost: resolver
        )
        XCTAssertEqual(markdown.text, "# Hello\n\nworld **wide** today")
        let text = try await PageFetcher.fetch(
            urlString: "https://example.com/page",
            format: .text,
            session: mockSession(),
            resolveHost: resolver
        )
        XCTAssertEqual(text.text, "Helloworld wide today")
        let raw = try await PageFetcher.fetch(
            urlString: "https://example.com/page",
            format: .html,
            session: mockSession(),
            resolveHost: resolver
        )
        XCTAssertEqual(raw.text, html)
    }

    func testPageFetcherFollowsRedirectsAndReturnsFinalURL() async throws {
        WebFetchMockURLProtocol.handler = { request in
            if request.url?.path == "/start" {
                return self.htmlResponse(
                    url: request.url!,
                    status: 302,
                    headers: ["Location": "/target", "Content-Type": "text/plain"],
                    body: ""
                )
            }
            return self.htmlResponse(
                url: request.url!,
                status: 200,
                headers: ["Content-Type": "text/plain"],
                body: "redirected"
            )
        }
        let page = try await PageFetcher.fetch(
            urlString: "https://example.com/start#fragment",
            format: .text,
            session: mockSession(),
            resolveHost: { _ in ["93.184.216.34"] }
        )
        XCTAssertEqual(page.text, "redirected")
        XCTAssertEqual(page.url.absoluteString, "https://example.com/target")
    }

    func testPageFetcherRejectsUnsafeRedirectsAndEndlessChains() async {
        WebFetchMockURLProtocol.handler = { request in
            self.htmlResponse(
                url: request.url!,
                status: 301,
                headers: ["Location": "file:///etc/passwd"],
                body: ""
            )
        }
        do {
            _ = try await PageFetcher.fetch(
                urlString: "https://example.com/a",
                format: .text,
                session: mockSession(),
                resolveHost: { _ in ["93.184.216.34"] }
            )
            XCTFail("Expected invalidURL")
        } catch let error as PageFetchError {
            guard case .invalidURL = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        WebFetchMockURLProtocol.handler = { request in
            let target = (request.url?.absoluteString ?? "https://example.com/a") + "x"
            return self.htmlResponse(
                url: request.url!,
                status: 307,
                headers: ["Location": target],
                body: ""
            )
        }
        do {
            _ = try await PageFetcher.fetch(
                urlString: "https://example.com/a",
                format: .text,
                session: mockSession(),
                resolveHost: { _ in ["93.184.216.34"] }
            )
            XCTFail("Expected tooManyRedirects")
        } catch let error as PageFetchError {
            guard case .tooManyRedirects = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPageFetcherRejectsCredentialsAndNonHTTPSchemes() async {
        do {
            _ = try await PageFetcher.fetch(
                urlString: "https://user@example.com/",
                session: mockSession(),
                resolveHost: { _ in
                    XCTFail("Network request should not run for credential URLs")
                    return ["93.184.216.34"]
                }
            )
            XCTFail("Expected credentials error")
        } catch let error as PageFetchError {
            guard case .credentials = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await PageFetcher.fetch(
                urlString: "file:///etc/passwd",
                session: mockSession(),
                resolveHost: { _ in
                    XCTFail("Network request should not run for non-HTTP schemes")
                    return ["93.184.216.34"]
                }
            )
            XCTFail("Expected invalidURL")
        } catch let error as PageFetchError {
            guard case .invalidURL = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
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

    func testPageFetcherRejectsUnsupportedContentTypes() async {
        WebFetchMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "image/png"]
            )!
            return (response, Data("png".utf8))
        }
        do {
            _ = try await PageFetcher.fetch(
                urlString: "https://example.com/image",
                format: .html,
                session: mockSession(),
                resolveHost: { _ in ["93.184.216.34"] }
            )
            XCTFail("Expected unsupportedImage")
        } catch let error as PageFetchError {
            guard case .unsupportedImage("image/png") = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        WebFetchMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/pdf"]
            )!
            return (response, Data("pdf".utf8))
        }
        do {
            _ = try await PageFetcher.fetch(
                urlString: "https://example.com/file",
                format: .html,
                session: mockSession(),
                resolveHost: { _ in ["93.184.216.34"] }
            )
            XCTFail("Expected unsupportedContentType")
        } catch let error as PageFetchError {
            guard case .unsupportedContentType("application/pdf") = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPageFetcherRetriesCloudflareChallengesWithHonestUserAgent() async throws {
        final class Counter: @unchecked Sendable {
            var count = 0
            var agents: [String?] = []
        }
        let counter = Counter()
        WebFetchMockURLProtocol.handler = { request in
            counter.count += 1
            counter.agents.append(request.value(forHTTPHeaderField: "User-Agent"))
            if counter.count == 1 {
                return self.htmlResponse(
                    url: request.url!,
                    status: 403,
                    headers: ["Content-Type": "text/plain", "cf-mitigated": "challenge"],
                    body: "challenge"
                )
            }
            return self.htmlResponse(
                url: request.url!,
                status: 200,
                headers: ["Content-Type": "text/plain"],
                body: "ok"
            )
        }
        let page = try await PageFetcher.fetch(
            urlString: "https://example.com/",
            format: .text,
            session: mockSession(),
            resolveHost: { _ in ["93.184.216.34"] }
        )
        XCTAssertEqual(page.text, "ok")
        XCTAssertEqual(counter.agents.count, 2)
        XCTAssertEqual(counter.agents[0], PageFetcher.openCodeUserAgent)
        XCTAssertEqual(counter.agents[1], "opencode")
    }

    func testPageFetcherMapsHTTPStatusErrors() async {
        WebFetchMockURLProtocol.handler = { request in
            self.htmlResponse(
                url: request.url!,
                status: 404,
                headers: ["Content-Type": "text/plain"],
                body: "missing"
            )
        }
        do {
            _ = try await PageFetcher.fetch(
                urlString: "https://example.com/missing",
                session: mockSession(),
                resolveHost: { _ in ["93.184.216.34"] }
            )
            XCTFail("Expected requestFailed")
        } catch let error as PageFetchError {
            guard case .requestFailed(let message) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
            XCTAssertEqual(message, "StatusCode: non 2xx status code (404 GET https://example.com/missing)")
            XCTAssertEqual(error.localizedDescription, message)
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
