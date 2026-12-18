import XCTest
@testable import LocalAgent

final class HuggingFaceImportTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.handler = nil
        super.tearDown()
    }

    func testParsesHuggingFaceLinks() throws {
        let page = try HuggingFaceLink.parse("https://huggingface.co/litert-community/Qwen3-0.6B")
        XCTAssertEqual(page.repoID, "litert-community/Qwen3-0.6B")
        XCTAssertEqual(page.revision, "main")
        XCTAssertNil(page.filePath)

        let direct = try HuggingFaceLink.parse("https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it-gpu.litertlm?download=true")
        XCTAssertEqual(direct.repoID, "litert-community/gemma-4-E2B-it-litert-lm")
        XCTAssertEqual(direct.revision, "main")
        XCTAssertEqual(direct.filePath, "gemma-4-E2B-it-gpu.litertlm")

        let blob = try HuggingFaceLink.parse("huggingface.co/org/model/blob/dev/sub/model.litertlm")
        XCTAssertEqual(blob.repoID, "org/model")
        XCTAssertEqual(blob.revision, "dev")
        XCTAssertEqual(blob.filePath, "sub/model.litertlm")

        let raw = try HuggingFaceLink.parse("litert-community/Qwen3-0.6B")
        XCTAssertEqual(raw.repoID, "litert-community/Qwen3-0.6B")
        XCTAssertEqual(raw.revision, "main")

        let tree = try HuggingFaceLink.parse("https://hf.co/org/repo/tree/main")
        XCTAssertEqual(tree.repoID, "org/repo")
        XCTAssertEqual(tree.revision, "main")
        XCTAssertNil(tree.filePath)
    }

    func testRejectsInvalidLinks() {
        XCTAssertThrowsError(try HuggingFaceLink.parse(""))
        XCTAssertThrowsError(try HuggingFaceLink.parse("   "))
        XCTAssertThrowsError(try HuggingFaceLink.parse("https://example.com/org/repo"))
        XCTAssertThrowsError(try HuggingFaceLink.parse("https://huggingface.co/onlyowner"))
        XCTAssertThrowsError(try HuggingFaceLink.parse("https://huggingface.co/datasets/org/repo"))
        XCTAssertThrowsError(try HuggingFaceLink.parse("https://huggingface.co/org/repo/issues"))
        XCTAssertThrowsError(try HuggingFaceLink.parse("not a link"))
    }

    func testBuildsDownloadURLAndDisplayName() {
        let url = HuggingFaceLink.downloadURL(
            repoID: "org/model",
            revision: "main",
            filePath: "nested/model file+1.litertlm"
        )
        XCTAssertEqual(url?.absoluteString, "https://huggingface.co/org/model/resolve/main/nested/model%20file%2B1.litertlm?download=true")
        XCTAssertEqual(HuggingFaceLink.suggestedName(forFileName: "Qwen3-0.6B_dynamic_wi4b32.litertlm"), "Qwen3-0.6B dynamic wi4b32")
    }

    func testResolverFindsAndSizesLiteRTLMFiles() async throws {
        let json = """
        [
          {"type":"file","path":"README.md","size":120},
          {"type":"directory","path":"assets"},
          {"type":"file","path":"model.litertlm","size":123,"lfs":{"size":999}}
        ]
        """
        let session = makeMockSession(status: 200, body: json)
        let resolved = try await HuggingFaceLink.resolve("https://huggingface.co/org/repo", session: session)
        XCTAssertEqual(resolved.repoID, "org/repo")
        XCTAssertEqual(resolved.files.count, 1)
        XCTAssertEqual(resolved.files[0].path, "model.litertlm")
        XCTAssertEqual(resolved.files[0].fileName, "model.litertlm")
        XCTAssertEqual(resolved.files[0].sizeBytes, 999)
        XCTAssertEqual(resolved.files[0].downloadURL.absoluteString, "https://huggingface.co/org/repo/resolve/main/model.litertlm?download=true")
    }

    func testResolverReturnsEveryBundleForRepositoryLinks() async throws {
        let json = """
        [
          {"type":"file","path":"Qwen3-0.6B.litertlm","size":100},
          {"type":"file","path":"Qwen3-0.6B_dynamic.litertlm","size":200},
          {"type":"file","path":"README.md","size":10}
        ]
        """
        let session = makeMockSession(status: 200, body: json)
        let resolved = try await HuggingFaceLink.resolve("litert-community/Qwen3-0.6B", session: session)
        XCTAssertEqual(resolved.files.map(\.path), ["Qwen3-0.6B.litertlm", "Qwen3-0.6B_dynamic.litertlm"])
    }

    func testResolverRejectsNonLiteRTMLink() async {
        let session = makeMockSession(status: 200, body: "[]")
        do {
            _ = try await HuggingFaceLink.resolve("https://huggingface.co/org/repo/resolve/main/model.gguf", session: session)
            XCTFail("Expected unsupported file error")
        } catch let error as HuggingFaceImportError {
            guard case .unsupportedFile = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testResolverMapsMissingRepository() async {
        let session = makeMockSession(status: 404, body: "{}")
        do {
            _ = try await HuggingFaceLink.resolve("https://huggingface.co/org/missing", session: session)
            XCTFail("Expected not found error")
        } catch let error as HuggingFaceImportError {
            guard case .repositoryNotFound = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private func makeMockSession(status: Int, body: String) -> URLSession {
        MockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(body.utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
