import Foundation

// MARK: - Link parsing

struct HuggingFaceReference: Equatable, Sendable {
    let repoID: String
    let revision: String
    let filePath: String?
}

struct HuggingFaceModelFile: Identifiable, Equatable, Sendable {
    let path: String
    let sizeBytes: Int64
    let downloadURL: URL

    var id: String { path }

    var fileName: String {
        (path as NSString).lastPathComponent
    }

    var displayName: String {
        HuggingFaceLink.suggestedName(forFileName: fileName)
    }

    var sizeLabel: String {
        sizeBytes > 0 ? ModelFormat.bytes(sizeBytes) : "Size unknown"
    }
}

struct HuggingFaceResolvedLink: Equatable, Sendable {
    let repoID: String
    let revision: String
    let files: [HuggingFaceModelFile]
    let pageURL: URL
}

enum HuggingFaceImportError: LocalizedError {
    case linkRequired
    case invalidLink
    case unsupportedFile
    case repositoryNotFound(String)
    case accessDenied
    case fileNotFound(String)
    case noModelFile(String)
    case invalidMetadata
    case network
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .linkRequired:
            return "Paste a Hugging Face link first."
        case .invalidLink:
            return "That doesn't look like a Hugging Face model link. Try a link like https://huggingface.co/litert-community/Qwen3-0.6B or a direct .litertlm file link."
        case .unsupportedFile:
            return "Hugging Face imports need a .litertlm LiteRT-LM model file."
        case .repositoryNotFound(let repo):
            return "Hugging Face couldn't find \(repo). Check the link and try again."
        case .accessDenied:
            return "This Hugging Face repository is private or gated. LocalAgent can only import public model files."
        case .fileNotFound(let path):
            return "Hugging Face couldn't find \(path) in this repository."
        case .noModelFile(let repo):
            return "\(repo) doesn't contain a .litertlm model file. Look for a LiteRT-LM bundle on Hugging Face."
        case .invalidMetadata:
            return "Hugging Face returned unexpected model information. Please try again."
        case .network:
            return "Couldn't reach Hugging Face. Check your internet connection and try again."
        case .server(let code):
            return "Hugging Face returned an error (HTTP \(code)). Please try again."
        }
    }
}

// MARK: - Link resolver

enum HuggingFaceLink {
    private struct TreeEntry: Decodable {
        struct LargeFile: Decodable {
            let size: Int64?
        }

        let type: String?
        let path: String
        let size: Int64?
        let lfs: LargeFile?

        var byteSize: Int64 {
            lfs?.size ?? size ?? 0
        }
    }

    private static let acceptedHosts: Set<String> = [
        "huggingface.co",
        "www.huggingface.co",
        "hf.co",
        "www.hf.co"
    ]

    /// Parses a model page URL (`/owner/repo`), file URL (`/owner/repo/resolve/main/file.litertlm`),
    /// blob URL (`/owner/repo/blob/main/file.litertlm`) or raw `owner/repo` identifier.
    static func parse(_ raw: String) throws -> HuggingFaceReference {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw HuggingFaceImportError.linkRequired }

        var candidate = trimmed
        let lower = candidate.lowercased()
        if !candidate.contains("://") {
            if lower.hasPrefix("huggingface.co/") || lower.hasPrefix("www.huggingface.co/")
                || lower.hasPrefix("hf.co/") || lower.hasPrefix("www.hf.co/") {
                candidate = "https://" + candidate
            } else if !candidate.contains("/") {
                throw HuggingFaceImportError.invalidLink
            } else {
                candidate = "https://huggingface.co/" + candidate
            }
        }

        guard let components = URLComponents(string: candidate),
              let host = components.host?.lowercased(),
              acceptedHosts.contains(host) else {
            throw HuggingFaceImportError.invalidLink
        }

        let parts = components.url?.pathComponents.filter { $0 != "/" } ?? []
        guard parts.count >= 2 else { throw HuggingFaceImportError.invalidLink }
        let owner = parts[0]
        let repo = parts[1]
        let reservedOwners: Set<String> = ["api", "datasets", "spaces", "models", "organizations", "settings"]
        guard !owner.isEmpty, !repo.isEmpty, !reservedOwners.contains(owner.lowercased()),
              isValidComponent(owner), isValidComponent(repo) else {
            throw HuggingFaceImportError.invalidLink
        }

        var revision = "main"
        var filePath: String?

        if parts.count > 2 {
            switch parts[2].lowercased() {
            case "resolve", "blob", "raw":
                guard parts.count >= 5 else { throw HuggingFaceImportError.invalidLink }
                revision = parts[3]
                let joined = parts[4...].joined(separator: "/")
                guard !joined.isEmpty else { throw HuggingFaceImportError.invalidLink }
                filePath = joined
            case "tree":
                guard parts.count >= 4 else { throw HuggingFaceImportError.invalidLink }
                revision = parts[3]
            default:
                throw HuggingFaceImportError.invalidLink
            }
        }

        guard isValidComponent(revision) else { throw HuggingFaceImportError.invalidLink }
        return HuggingFaceReference(repoID: "\(owner)/\(repo)", revision: revision, filePath: filePath)
    }

    private static func isValidComponent(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func downloadURL(repoID: String, revision: String, filePath: String) -> URL? {
        let encodedRepo = repoID.split(separator: "/").map { encodePathSegment(String($0)) }.joined(separator: "/")
        let encodedRevision = encodePathSegment(revision)
        let encodedFile = filePath.split(separator: "/", omittingEmptySubsequences: false)
            .map { encodePathSegment(String($0)) }
            .joined(separator: "/")
        let string = "https://huggingface.co/\(encodedRepo)/resolve/\(encodedRevision)/\(encodedFile)?download=true"
        return URL(string: string)
    }

    private static func encodePathSegment(_ segment: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    static func suggestedName(forFileName fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = base.isEmpty ? "Imported model" : base
        return String(name.prefix(40))
    }

    /// Resolves a pasted link into the repository metadata and the available
    /// `.litertlm` files. Direct file links always resolve to one file.
    static func resolve(_ raw: String, session: URLSession = .shared) async throws -> HuggingFaceResolvedLink {
        let reference = try parse(raw)

        if let explicit = reference.filePath, !explicit.lowercased().hasSuffix(".litertlm") {
            throw HuggingFaceImportError.unsupportedFile
        }

        let entries = try await fetchTree(reference: reference, session: session)
        let files = entries.filter { ($0.type ?? "file") != "directory" }

        let selected: [TreeEntry]
        if let wanted = reference.filePath {
            if let exact = files.first(where: { $0.path == wanted }) {
                selected = [exact]
            } else if let insensitive = files.first(where: { $0.path.caseInsensitiveCompare(wanted) == .orderedSame }) {
                selected = [insensitive]
            } else {
                throw HuggingFaceImportError.fileNotFound(wanted)
            }
        } else {
            selected = files
                .filter { $0.path.lowercased().hasSuffix(".litertlm") }
                .sorted { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
            guard !selected.isEmpty else {
                throw HuggingFaceImportError.noModelFile(reference.repoID)
            }
        }

        let resolvedFiles: [HuggingFaceModelFile] = selected.compactMap { entry in
            guard entry.path.lowercased().hasSuffix(".litertlm"),
                  let url = downloadURL(repoID: reference.repoID, revision: reference.revision, filePath: entry.path) else {
                return nil
            }
            return HuggingFaceModelFile(path: entry.path, sizeBytes: entry.byteSize, downloadURL: url)
        }
        guard !resolvedFiles.isEmpty else {
            throw HuggingFaceImportError.noModelFile(reference.repoID)
        }
        guard let pageURL = URL(string: "https://huggingface.co/\(reference.repoID)") else {
            throw HuggingFaceImportError.invalidLink
        }
        return HuggingFaceResolvedLink(
            repoID: reference.repoID,
            revision: reference.revision,
            files: resolvedFiles,
            pageURL: pageURL
        )
    }

    private static func fetchTree(reference: HuggingFaceReference, session: URLSession) async throws -> [TreeEntry] {
        let encodedRevision = encodePathSegment(reference.revision)
        let string = "https://huggingface.co/api/models/\(reference.repoID)/tree/\(encodedRevision)?recursive=true"
        guard let url = URL(string: string) else { throw HuggingFaceImportError.invalidLink }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("LocalAgent/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw HuggingFaceImportError.network
        }
        guard let http = response as? HTTPURLResponse else {
            throw HuggingFaceImportError.invalidMetadata
        }
        switch http.statusCode {
        case 200..<300:
            break
        case 401, 403:
            throw HuggingFaceImportError.accessDenied
        case 404:
            throw HuggingFaceImportError.repositoryNotFound(reference.repoID)
        default:
            throw HuggingFaceImportError.server(http.statusCode)
        }
        do {
            return try JSONDecoder().decode([TreeEntry].self, from: data)
        } catch {
            throw HuggingFaceImportError.invalidMetadata
        }
    }
}
