import Foundation
import Observation
import LiteRTLM

// MARK: - Download state

enum DownloadPhase: Equatable {
    case downloading
    case paused(String?)
    case preparing
    case failed(String)
}

struct DownloadProgress: Equatable {
    var phase: DownloadPhase
    var bytesDownloaded: Int64
    var totalBytes: Int64
    var bytesPerSecond: Double = 0

    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(bytesDownloaded) / Double(totalBytes)))
    }

    var etaSeconds: Double? {
        guard bytesPerSecond > 1, totalBytes > bytesDownloaded else { return nil }
        return Double(totalBytes - bytesDownloaded) / bytesPerSecond
    }
}

enum ModelImportError: LocalizedError {
    case unsupportedFile
    case notAnLLM
    case invalidBundle(String)
    case diskCopyFailed(String)
    case busy

    var errorDescription: String? {
        switch self {
        case .unsupportedFile:
            return "Choose a .litertlm model file."
        case .notAnLLM:
            return "That file is not a LiteRT-LM language model bundle."
        case .invalidBundle(let details):
            return "LocalAgent couldn't read this model file. \(details)"
        case .diskCopyFailed(let details):
            return "Couldn't copy the model into LocalAgent's storage. \(details)"
        case .busy:
            return "Stop the current response before importing a model."
        }
    }
}

// MARK: - URLSession delegate

final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    var onProgress: (@Sendable (String, Int, Int64, Int64) -> Void)?
    var onFinish: (@Sendable (String, Int, URL) -> Void)?
    var onComplete: (@Sendable (String, Int, String?, Int?, Data?) -> Void)?

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let description = downloadTask.taskDescription else { return }
        onProgress?(description, downloadTask.taskIdentifier, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let description = downloadTask.taskDescription else { return }
        onFinish?(description, downloadTask.taskIdentifier, location)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let description = task.taskDescription else { return }
        let nsError: NSError? = error.map { $0 as NSError }
        let resumeData = nsError?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        onComplete?(description, task.taskIdentifier, error?.localizedDescription, nsError?.code, resumeData)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        BackgroundSessionCompletionStore.shared.finish(for: ModelDownloadSession.identifier)
    }
}

// MARK: - Model manager

private final class DownloadTaskBox: @unchecked Sendable {
    let task: URLSessionDownloadTask

    init(_ task: URLSessionDownloadTask) {
        self.task = task
    }
}

@MainActor
@Observable
final class ModelManager {
    static let shared = ModelManager()

    var progress: [String: DownloadProgress] = [:]
    var importedModels: [LocalModel] = []
    var isImporting: Bool = false
    var preparingModelIDs: Set<String> = []

    @ObservationIgnored private let downloadDelegate = ModelDownloadDelegate()
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var activeTaskIDs: [String: Int] = [:]
    @ObservationIgnored private var resumeData: [String: Data] = [:]
    @ObservationIgnored private var expectedSizes: [String: Int64] = [:]
    @ObservationIgnored private var lastSampleTime: [String: Date] = [:]
    @ObservationIgnored private var lastSampleBytes: [String: Int64] = [:]
    @ObservationIgnored private var attemptResumed: [String: Bool] = [:]
    @ObservationIgnored private var attemptStartBytes: [String: Int64] = [:]
    @ObservationIgnored private var attemptStartedAt: [String: Date] = [:]
    @ObservationIgnored private var cancelledTaskIDs: Set<Int> = []

    init() {
        ModelStorage.prepare()
        migrateLegacyDownloads()
        loadImportedModels()
        configureDelegate()
        configureSession()
    }

    /// Wire delegate callbacks before creating the background session so an
    /// immediately-delivered relaunch callback cannot be dropped.
    private func configureDelegate() {
        downloadDelegate.onProgress = { [weak self] description, taskID, written, expected in
            Task { @MainActor [weak self] in
                self?.handleProgress(description: description, taskID: taskID, written: written, expected: expected)
            }
        }
        downloadDelegate.onFinish = { description, taskID, location in
            guard let parsed = ModelStorage.parseTaskDescription(description) else { return }
            let result = ModelStorage.installDownloadedFile(location: location, modelID: parsed.modelID, fileName: parsed.fileName)
            Task { @MainActor [weak self] in
                self?.handleInstall(modelID: parsed.modelID, fileName: parsed.fileName, taskID: taskID, result: result)
            }
        }
        downloadDelegate.onComplete = { [weak self] description, taskID, errorMessage, errorCode, resumeData in
            Task { @MainActor [weak self] in
                self?.handleComplete(
                    description: description,
                    taskID: taskID,
                    errorMessage: errorMessage,
                    errorCode: errorCode,
                    resumeData: resumeData
                )
            }
        }
    }

    /// 1.3 and earlier shipped separate "128K" Gemma entries and 32K standard
    /// bundles. 1.4 uses one 128K-capable Gemma bundle per size, so move a
    /// previously downloaded GPU bundle into the unified slot and remove the
    /// obsolete standard bundles.
    private func migrateLegacyDownloads() {
        let fm = FileManager.default
        let legacyGPU: [(oldID: String, oldFile: String, newID: String, newFile: String)] = [
            ("gemma-4-e2b-128k", "gemma-4-E2B-it-gpu.litertlm", "gemma-4-e2b", "gemma-4-E2B-it-gpu.litertlm"),
            ("gemma-4-e4b-128k", "gemma-4-E4B-it-gpu.litertlm", "gemma-4-e4b", "gemma-4-E4B-it-gpu.litertlm")
        ]
        for item in legacyGPU {
            let oldDirectory = ModelStorage.catalogDirectory(for: item.oldID)
            let oldURL = oldDirectory.appendingPathComponent(item.oldFile)
            let newURL = ModelStorage.catalogFileURL(modelID: item.newID, fileName: item.newFile)
            if fm.fileExists(atPath: oldURL.path), !fm.fileExists(atPath: newURL.path) {
                do {
                    try fm.createDirectory(at: newURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: oldURL, to: newURL)
                } catch {
                    // Leave the old file in place if the move fails; the user can redownload.
                }
            }
            if fm.fileExists(atPath: oldDirectory.path) {
                try? fm.removeItem(at: oldDirectory)
            }
        }

        let legacyStandard: [(id: String, file: String)] = [
            ("gemma-4-e2b", "gemma-4-E2B-it.litertlm"),
            ("gemma-4-e4b", "gemma-4-E4B-it.litertlm")
        ]
        for item in legacyStandard {
            let url = ModelStorage.catalogFileURL(modelID: item.id, fileName: item.file)
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }
    }

    private func configureSession() {
        let configuration = URLSessionConfiguration.background(withIdentifier: ModelDownloadSession.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.shouldUseExtendedBackgroundIdleMode = true
        configuration.allowsCellularAccess = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.timeoutIntervalForRequest = 7 * 24 * 3600
        configuration.timeoutIntervalForResource = 7 * 24 * 3600
        configuration.waitsForConnectivity = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 3
        let created = URLSession(configuration: configuration, delegate: downloadDelegate, delegateQueue: nil)
        session = created

        // Reattach to downloads that survived a background suspension or relaunch.
        created.getAllTasks { [weak self] tasks in
            let active: [(taskID: Int, description: String, task: DownloadTaskBox)] = tasks.compactMap { task in
                guard let download = task as? URLSessionDownloadTask,
                      let description = download.taskDescription else { return nil }
                return (download.taskIdentifier, description, DownloadTaskBox(download))
            }
            Task { @MainActor [weak self] in
                self?.adoptBackgroundTasks(active)
            }
        }
    }

    private func adoptBackgroundTasks(_ active: [(taskID: Int, description: String, task: DownloadTaskBox)]) {
        for item in active {
            guard let parsed = ModelStorage.parseTaskDescription(item.description) else { continue }
            let id = parsed.modelID
            guard activeTaskIDs[id] == nil else { continue }
            let model = catalogModel(withID: id)
            // The completion callback may already have installed this file
            // before `getAllTasks` finishes during a background relaunch.
            if preparingModelIDs.contains(id) || (model.map { isDownloaded($0) } ?? false) {
                continue
            }
            activeTaskIDs[id] = item.taskID
            tasks[id] = item.task.task
            let expected = model?.sizeBytes ?? expectedSizes[id] ?? 0
            expectedSizes[id] = expected
            if progress[id] == nil {
                progress[id] = DownloadProgress(
                    phase: .downloading,
                    bytesDownloaded: 0,
                    totalBytes: max(expected, 1),
                    bytesPerSecond: 0
                )
            }
            attemptStartedAt[id] = Date()
        }
    }

    // MARK: Local files

    func localFileURL(for model: LocalModel) -> URL {
        ModelStorage.fileURL(for: model)
    }

    func isDownloaded(_ model: LocalModel) -> Bool {
        if preparingModelIDs.contains(model.id) { return false }
        let url = localFileURL(for: model)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard model.sizeBytes > 0 else { return true }
        guard let size = ModelStorage.fileSize(at: url) else { return false }
        return size == model.sizeBytes
    }

    func downloadedFileURL(for model: LocalModel) -> URL? {
        isDownloaded(model) ? localFileURL(for: model) : nil
    }

    var downloadedModels: [LocalModel] {
        (ModelCatalog.builtIn + importedModels).filter { isDownloaded($0) }
    }

    var totalStorageBytes: Int64 {
        downloadedModels.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    var activeDownloadCount: Int {
        progress.values.filter {
            if case .downloading = $0.phase { return true }
            return false
        }.count
    }

    // MARK: Download control

    func startDownload(_ model: LocalModel) {
        guard let url = model.downloadURL else { return }
        guard !preparingModelIDs.contains(model.id) else { return }
        guard !isDownloaded(model) else {
            progress[model.id] = nil
            return
        }
        guard activeTaskIDs[model.id] == nil, let session else { return }

        expectedSizes[model.id] = model.sizeBytes
        lastSampleTime[model.id] = nil
        lastSampleBytes[model.id] = nil

        let savedResume = resumeData[model.id] ?? ModelStorage.loadResumeData(for: model.id)
        let task: URLSessionDownloadTask
        if let savedResume, !savedResume.isEmpty {
            resumeData[model.id] = savedResume
            attemptResumed[model.id] = true
            attemptStartBytes[model.id] = progress[model.id]?.bytesDownloaded ?? 0
            task = session.downloadTask(withResumeData: savedResume)
            var current = progress[model.id] ?? DownloadProgress(phase: .downloading, bytesDownloaded: 0, totalBytes: model.sizeBytes)
            current.phase = .downloading
            current.totalBytes = max(current.totalBytes, 1)
            progress[model.id] = current
        } else {
            attemptResumed[model.id] = false
            attemptStartBytes[model.id] = 0
            var request = URLRequest(url: url)
            // Keep the request timeout aligned with the background session so
            // slow transfers are not cancelled by the URLRequest default.
            request.timeoutInterval = 7 * 24 * 3600
            request.setValue("LocalAgent/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            task = session.downloadTask(with: request)
            progress[model.id] = DownloadProgress(phase: .downloading, bytesDownloaded: 0, totalBytes: model.sizeBytes, bytesPerSecond: 0)
            resumeData[model.id] = nil
            ModelStorage.clearResumeData(for: model.id)
        }

        task.taskDescription = ModelStorage.makeTaskDescription(modelID: model.id, fileName: model.fileName)
        attemptStartedAt[model.id] = Date()
        activeTaskIDs[model.id] = task.taskIdentifier
        tasks[model.id] = task
        task.resume()
    }

    func resumeDownload(_ model: LocalModel) {
        startDownload(model)
    }

    func pauseDownload(_ model: LocalModel) {
        let id = model.id
        guard let task = tasks[id], activeTaskIDs[id] == task.taskIdentifier else { return }
        let bytes = progress[id]?.bytesDownloaded ?? 0
        if var current = progress[id] {
            current.phase = .paused(nil)
            current.bytesPerSecond = 0
            progress[id] = current
        } else {
            progress[id] = DownloadProgress(phase: .paused(nil), bytesDownloaded: bytes, totalBytes: model.sizeBytes)
        }
        activeTaskIDs[id] = nil
        tasks[id] = nil
        lastSampleTime[id] = nil
        lastSampleBytes[id] = nil

        task.cancel(byProducingResumeData: { [weak self] data in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Ignore stale callbacks if the download was resumed, cancelled or
                // already completed while resume data was being produced.
                guard self.activeTaskIDs[id] == nil,
                      let current = self.progress[id],
                      case .paused = current.phase else { return }
                if let data, !data.isEmpty {
                    self.resumeData[id] = data
                    ModelStorage.saveResumeData(data, for: id)
                } else {
                    // No resume blob: the next attempt has to start from zero.
                    self.resumeData[id] = nil
                    ModelStorage.clearResumeData(for: id)
                    var reset = current
                    reset.bytesDownloaded = 0
                    self.progress[id] = reset
                }
            }
        })
    }

    func cancelDownload(_ model: LocalModel) {
        let id = model.id
        activeTaskIDs[id] = nil
        let task = tasks.removeValue(forKey: id)
        if let task {
            cancelledTaskIDs.insert(task.taskIdentifier)
            task.cancel()
        }
        progress[id] = nil
        resumeData[id] = nil
        lastSampleTime[id] = nil
        lastSampleBytes[id] = nil
        attemptResumed[id] = nil
        ModelStorage.clearResumeData(for: id)
        // Cancelling a Hugging Face import before it finishes removes the
        // placeholder row. Downloaded imports keep their local file and are
        // removed only through Delete.
        if model.isImported {
            let path = localFileURL(for: model).path
            if !FileManager.default.fileExists(atPath: path) {
                importedModels.removeAll { $0.id == id }
                saveImportedModels()
            }
        }
    }

    /// Deletes the downloaded bytes (catalog or imported) and any resume data.
    func deleteModel(_ model: LocalModel) {
        cancelDownload(model)
        if model.isImported {
            ModelStorage.deleteFile(at: localFileURL(for: model))
            importedModels.removeAll { $0.id == model.id }
            saveImportedModels()
        } else {
            ModelStorage.deleteModelFiles(for: model)
        }
    }

    func clearDownloadError(_ model: LocalModel) {
        if let current = progress[model.id], case .failed = current.phase {
            progress[model.id] = nil
        }
    }

    // MARK: Delegate handling (main actor)

    private func handleProgress(description: String, taskID: Int, written: Int64, expected: Int64) {
        guard let parsed = ModelStorage.parseTaskDescription(description) else { return }
        let id = parsed.modelID
        if let active = activeTaskIDs[id], active != taskID { return }
        if activeTaskIDs[id] == nil {
            activeTaskIDs[id] = taskID
            if expectedSizes[id] == nil {
                expectedSizes[id] = catalogModel(withID: id)?.sizeBytes ?? 0
            }
        }

        let fallbackTotal = expectedSizes[id] ?? 1
        let total = expected > 0 ? expected : fallbackTotal
        let now = Date()

        var speed = progress[id]?.bytesPerSecond ?? 0
        if let lastTime = lastSampleTime[id], let lastBytes = lastSampleBytes[id] {
            let deltaTime = now.timeIntervalSince(lastTime)
            if deltaTime >= 0.35 {
                let instant = Double(max(0, written - lastBytes)) / deltaTime
                speed = speed <= 0 ? instant : speed * 0.72 + instant * 0.28
                lastSampleTime[id] = now
                lastSampleBytes[id] = written
            }
        } else {
            lastSampleTime[id] = now
            lastSampleBytes[id] = written
        }

        progress[id] = DownloadProgress(phase: .downloading, bytesDownloaded: written, totalBytes: total, bytesPerSecond: speed)
    }

    private func handleInstall(modelID: String, fileName: String, taskID: Int, result: ModelStorage.InstallResult) {
        let isImportedDownload = modelID.hasPrefix("imported-")

        // A newer task replaced this one: discard the stale file.
        if let active = activeTaskIDs[modelID], active != taskID {
            if case .success(let url) = result { ModelStorage.deleteFile(at: url) }
            return
        }

        // The user cancelled this download while it was finishing.
        if cancelledTaskIDs.remove(taskID) != nil {
            if case .success(let url) = result { ModelStorage.deleteFile(at: url) }
            return
        }

        // The app can be relaunched in the background to deliver this completion,
        // before `getAllTasks` has adopted the task into `activeTaskIDs`.
        if activeTaskIDs[modelID] == nil {
            // The download was paused while the final file was being moved. If
            // it was only paused and the bytes are complete, keep them.
            if let current = progress[modelID], case .paused = current.phase {
                if case .success(let url) = result {
                    let expected = expectedSizes[modelID] ?? 0
                    let actual = ModelStorage.fileSize(at: url) ?? 0
                    if expected > 0, actual == expected {
                        if isImportedDownload {
                            beginFinalizingImportedDownload(modelID: modelID, actualBytes: actual, expectedBytes: expected)
                        } else {
                            progress[modelID] = nil
                        }
                        resumeData[modelID] = nil
                        ModelStorage.clearResumeData(for: modelID)
                    } else {
                        ModelStorage.deleteFile(at: url)
                    }
                }
                return
            }
            activeTaskIDs[modelID] = taskID
            if expectedSizes[modelID] == nil {
                expectedSizes[modelID] = catalogModel(withID: modelID)?.sizeBytes ?? 0
            }
            if progress[modelID] == nil {
                progress[modelID] = DownloadProgress(
                    phase: .downloading,
                    bytesDownloaded: 0,
                    totalBytes: max(expectedSizes[modelID] ?? 0, 1),
                    bytesPerSecond: 0
                )
            }
        }

        activeTaskIDs[modelID] = nil
        tasks[modelID] = nil
        lastSampleTime[modelID] = nil
        lastSampleBytes[modelID] = nil

        let expected = expectedSizes[modelID] ?? 0
        switch result {
        case .failure(let message):
            setFailure(modelID: modelID, message: "Couldn't save the model file. \(message)")
        case .success(let url):
            let actual = ModelStorage.fileSize(at: url) ?? 0
            if expected > 0 && actual != expected {
                ModelStorage.deleteFile(at: url)
                setFailure(
                    modelID: modelID,
                    message: "The download was incomplete (\(ModelFormat.bytes(actual)) of \(ModelFormat.bytes(expected))). Tap Retry to download it again."
                )
            } else {
                resumeData[modelID] = nil
                attemptResumed[modelID] = nil
                ModelStorage.clearResumeData(for: modelID)
                if isImportedDownload {
                    beginFinalizingImportedDownload(modelID: modelID, actualBytes: actual, expectedBytes: expected)
                } else {
                    progress[modelID] = nil
                }
            }
        }
    }

    private func beginFinalizingImportedDownload(modelID: String, actualBytes: Int64, expectedBytes: Int64) {
        preparingModelIDs.insert(modelID)
        progress[modelID] = DownloadProgress(
            phase: .preparing,
            bytesDownloaded: actualBytes,
            totalBytes: max(actualBytes, expectedBytes),
            bytesPerSecond: 0
        )
        Task { @MainActor [weak self] in
            await self?.finalizeImportedDownload(modelID: modelID)
        }
    }

    private func handleComplete(description: String, taskID: Int, errorMessage: String?, errorCode: Int?, resumeData newResumeData: Data?) {
        guard let parsed = ModelStorage.parseTaskDescription(description) else { return }
        let modelID = parsed.modelID
        if let active = activeTaskIDs[modelID], active != taskID { return }

        if activeTaskIDs[modelID] == nil {
            if cancelledTaskIDs.remove(taskID) != nil { return }
            if errorMessage == nil { return }
            if errorCode == NSURLErrorCancelled { return }
            // Background relaunch failure before the task was adopted.
            activeTaskIDs[modelID] = taskID
            if expectedSizes[modelID] == nil {
                expectedSizes[modelID] = catalogModel(withID: modelID)?.sizeBytes ?? 0
            }
            if progress[modelID] == nil {
                progress[modelID] = DownloadProgress(
                    phase: .downloading,
                    bytesDownloaded: 0,
                    totalBytes: max(expectedSizes[modelID] ?? 0, 1),
                    bytesPerSecond: 0
                )
            }
        }

        // A nil error means didFinishDownloadingTo ran (or is about to run) and
        // handleInstall owns the result. Ignore completion here so the two
        // main-actor callbacks cannot race each other.
        guard let errorMessage else { return }

        if errorCode == NSURLErrorCancelled {
            return
        }

        let wasResumed = attemptResumed[modelID] ?? false
        let startedAt = attemptStartedAt[modelID] ?? Date()
        let startBytes = attemptStartBytes[modelID] ?? 0
        let currentBytes = progress[modelID]?.bytesDownloaded ?? 0
        let elapsed = Date().timeIntervalSince(startedAt)

        // A resume blob can go stale if the remote file changed. If a resumed
        // task fails almost immediately without progress, restart cleanly once.
        if wasResumed && currentBytes <= startBytes && elapsed < 4 {
            activeTaskIDs[modelID] = nil
            tasks[modelID] = nil
            resumeData[modelID] = nil
            ModelStorage.clearResumeData(for: modelID)
            attemptResumed[modelID] = false
            if let model = catalogModel(withID: modelID) {
                startDownload(model)
                return
            }
        }

        activeTaskIDs[modelID] = nil
        tasks[modelID] = nil
        lastSampleTime[modelID] = nil
        lastSampleBytes[modelID] = nil

        if let newResumeData, !newResumeData.isEmpty {
            resumeData[modelID] = newResumeData
            ModelStorage.saveResumeData(newResumeData, for: modelID)
            var current = progress[modelID] ?? DownloadProgress(phase: .paused(nil), bytesDownloaded: startBytes, totalBytes: expectedSizes[modelID] ?? 0)
            current.phase = .paused("Connection interrupted. Tap Resume to continue.")
            current.bytesPerSecond = 0
            progress[modelID] = current
        } else {
            setFailure(modelID: modelID, message: "The download failed. \(errorMessage) Tap Retry to try again.")
        }
    }

    private func setFailure(modelID: String, message: String) {
        let existing = progress[modelID]
        progress[modelID] = DownloadProgress(
            phase: .failed(message),
            bytesDownloaded: existing?.bytesDownloaded ?? 0,
            totalBytes: existing?.totalBytes ?? (expectedSizes[modelID] ?? 0),
            bytesPerSecond: 0
        )
        resumeData[modelID] = nil
        ModelStorage.clearResumeData(for: modelID)
    }

    private func catalogModel(withID id: String) -> LocalModel? {
        ModelCatalog.model(withID: id) ?? importedModels.first { $0.id == id }
    }

    // MARK: Importing local .litertlm files

    struct BundleInspection: Sendable {
        let sizeBytes: Int64
        let maxContextTokens: Int
        let defaultContextTokens: Int
        let supportsThinking: Bool
        let supportsTools: Bool
    }

    nonisolated static func inspectBundle(at url: URL) throws -> BundleInspection {
        let maxContextCap = 131_072
        do {
            let info = try ModelInfo(throwingModelPath: url.path)
            guard info.isLlmModel() else { throw ModelImportError.notAnLLM }
            let llm = info.llm
            let size = ModelStorage.fileSize(at: url) ?? 0
            let reportedMax = info.maxContextTokens()
            let maxContext = reportedMax > 0 ? min(reportedMax, maxContextCap) : 8192
            let safeMax = max(1024, maxContext)
            let defaultContext = min(8192, safeMax)
            let tools = llm?.supportsFunctionCalling() ?? false
            let thinking = llm?.supportsThinking() ?? false
            return BundleInspection(
                sizeBytes: size,
                maxContextTokens: safeMax,
                defaultContextTokens: defaultContext,
                supportsThinking: thinking,
                supportsTools: tools
            )
        } catch let error as ModelImportError {
            throw error
        } catch {
            throw ModelImportError.invalidBundle(error.localizedDescription.truncated(to: 220))
        }
    }

    nonisolated static func ramClass(forSizeBytes sizeBytes: Int64) -> (min: Int, recommended: Int) {
        let gigabytes = Double(sizeBytes) / 1_000_000_000.0
        if gigabytes >= 4 { return (8, 12) }
        if gigabytes >= 1 { return (6, 8) }
        return (4, 6)
    }

    func importModel(from sourceURL: URL) async throws -> LocalModel {
        isImporting = true
        defer { isImporting = false }

        let originalName = sourceURL.lastPathComponent
        guard originalName.lowercased().hasSuffix(".litertlm") else {
            throw ModelImportError.unsupportedFile
        }
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let id = "imported-" + UUID().uuidString.prefix(8).lowercased()
        let destination = ModelStorage.importedDirectory.appendingPathComponent("\(id).litertlm", isDirectory: false)
        let originalBaseName = (originalName as NSString).deletingPathExtension

        let model: LocalModel
        do {
            model = try await Task.detached(priority: .userInitiated) { () -> LocalModel in
                let fm = FileManager.default
                do {
                    try fm.createDirectory(at: ModelStorage.importedDirectory, withIntermediateDirectories: true)
                    if fm.fileExists(atPath: destination.path) {
                        try fm.removeItem(at: destination)
                    }
                    try fm.copyItem(at: sourceURL, to: destination)
                } catch {
                    throw ModelImportError.diskCopyFailed(error.localizedDescription)
                }

                do {
                    let inspection = try ModelManager.inspectBundle(at: destination)
                    let baseName = originalBaseName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = baseName.isEmpty ? "Imported model" : String(baseName.prefix(40))
                    let details = "A local .litertlm bundle imported from Files. Metadata reports \(ModelFormat.context(inspection.maxContextTokens)) max context, tool calling \(inspection.supportsTools ? "available" : "not advertised") and thinking \(inspection.supportsThinking ? "available" : "not advertised")."
                    let ram = ModelManager.ramClass(forSizeBytes: inspection.sizeBytes)
                    return LocalModel(
                        id: id,
                        name: name,
                        shortName: name,
                        family: .custom,
                        tagline: "Imported LiteRT-LM bundle",
                        details: details,
                        repo: "",
                        fileName: "\(id).litertlm",
                        downloadURL: nil,
                        sizeBytes: inspection.sizeBytes,
                        minRAMGB: ram.min,
                        recommendedRAMGB: ram.recommended,
                        defaultContextTokens: inspection.defaultContextTokens,
                        maxContextTokens: inspection.maxContextTokens,
                        supportsThinking: inspection.supportsThinking,
                        supportsTools: inspection.supportsTools,
                        isRecommended: false
                    )
                } catch {
                    ModelStorage.deleteFile(at: destination)
                    throw error
                }
            }.value
        } catch {
            throw error
        }

        importedModels.append(model)
        saveImportedModels()
        return model
    }

    // MARK: Importing from a Hugging Face link

    /// Resolves a Hugging Face model page or direct `.litertlm` link into the
    /// model file(s) it contains. Network work happens off the main actor.
    func resolveHuggingFaceLink(_ raw: String) async throws -> HuggingFaceResolvedLink {
        try await HuggingFaceLink.resolve(raw)
    }

    /// Creates an imported-model row and starts the download. Once complete,
    /// the bundle is inspected on a background task and the row is finalized
    /// with its real context window and capability metadata.
    func beginHuggingFaceImport(from resolved: HuggingFaceResolvedLink, file: HuggingFaceModelFile) throws -> LocalModel {
        if let existing = importedModels.first(where: {
            $0.repo == resolved.repoID && $0.fileName == file.fileName
        }) {
            if !isDownloaded(existing) {
                startDownload(existing)
            }
            return existing
        }

        let id = "imported-" + UUID().uuidString.prefix(8).lowercased()
        let name = file.displayName
        let ram = Self.ramClass(forSizeBytes: file.sizeBytes)
        let model = LocalModel(
            id: id,
            name: name,
            shortName: name,
            family: .custom,
            tagline: "Imported from Hugging Face",
            details: "A .litertlm bundle from huggingface.co/\(resolved.repoID). LocalAgent reads its context length, memory needs, tool support and thinking support automatically once the download finishes.",
            repo: resolved.repoID,
            fileName: file.fileName,
            downloadURL: file.downloadURL,
            sizeBytes: file.sizeBytes,
            minRAMGB: ram.min,
            recommendedRAMGB: ram.recommended,
            defaultContextTokens: 8192,
            maxContextTokens: 8192,
            supportsThinking: false,
            supportsTools: false,
            isRecommended: false
        )
        importedModels.append(model)
        saveImportedModels()
        startDownload(model)
        return model
    }

    private func finalizeImportedDownload(modelID: String) async {
        let importURL = ModelStorage.importedDirectory.appendingPathComponent("\(modelID).litertlm", isDirectory: false)
        guard let index = importedModels.firstIndex(where: { $0.id == modelID }) else {
            ModelStorage.deleteFile(at: importURL)
            preparingModelIDs.remove(modelID)
            progress[modelID] = nil
            return
        }
        let placeholder = importedModels[index]

        let inspection: BundleInspection
        do {
            inspection = try await Task.detached(priority: .userInitiated) {
                try ModelManager.inspectBundle(at: importURL)
            }.value
        } catch {
            guard importedModels.contains(where: { $0.id == modelID }) else {
                ModelStorage.deleteFile(at: importURL)
                preparingModelIDs.remove(modelID)
                progress[modelID] = nil
                return
            }
            ModelStorage.deleteFile(at: importURL)
            preparingModelIDs.remove(modelID)
            let reason = (error as? ModelImportError)?.localizedDescription ?? error.localizedDescription
            setFailure(modelID: modelID, message: "Couldn't read this model bundle. \(reason) Tap Retry to download it again.")
            return
        }

        guard let currentIndex = importedModels.firstIndex(where: { $0.id == modelID }) else {
            ModelStorage.deleteFile(at: importURL)
            preparingModelIDs.remove(modelID)
            progress[modelID] = nil
            return
        }

        let source = placeholder.repo.isEmpty ? "Hugging Face" : "huggingface.co/\(placeholder.repo)"
        let details = "A local .litertlm bundle imported from \(source). Metadata reports \(ModelFormat.context(inspection.maxContextTokens)) max context, tool calling \(inspection.supportsTools ? "available" : "not advertised") and thinking \(inspection.supportsThinking ? "available" : "not advertised")."
        let ram = Self.ramClass(forSizeBytes: inspection.sizeBytes)
        let updated = LocalModel(
            id: placeholder.id,
            name: placeholder.name,
            shortName: placeholder.shortName,
            family: .custom,
            tagline: placeholder.tagline,
            details: details,
            repo: placeholder.repo,
            fileName: placeholder.fileName,
            downloadURL: placeholder.downloadURL,
            sizeBytes: inspection.sizeBytes,
            minRAMGB: ram.min,
            recommendedRAMGB: ram.recommended,
            defaultContextTokens: inspection.defaultContextTokens,
            maxContextTokens: inspection.maxContextTokens,
            supportsThinking: inspection.supportsThinking,
            supportsTools: inspection.supportsTools,
            isRecommended: false
        )
        importedModels[currentIndex] = updated
        preparingModelIDs.remove(modelID)
        progress[modelID] = nil
        saveImportedModels()
    }

    private func loadImportedModels() {
        guard let data = try? Data(contentsOf: ModelStorage.importedModelsIndexURL),
              let decoded = try? JSONDecoder().decode([LocalModel].self, from: data) else {
            importedModels = []
            return
        }
        // Keep placeholders for in-flight background downloads too. Completed
        // downloads have their file installed before their metadata is finalized.
        importedModels = decoded
    }

    private func saveImportedModels() {
        guard let data = try? JSONEncoder().encode(importedModels) else { return }
        try? FileManager.default.createDirectory(at: ModelStorage.applicationSupportDirectory, withIntermediateDirectories: true)
        try? data.write(to: ModelStorage.importedModelsIndexURL, options: .atomic)
    }
}
