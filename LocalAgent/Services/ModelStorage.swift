import Foundation

/// Locations for downloaded models, imported models, resume data and chats.
enum ModelStorage {
    static let folderName = "LocalAgent"

    static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent(folderName, isDirectory: true)
    }

    static var cachesDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent(folderName, isDirectory: true)
    }

    static var modelsDirectory: URL {
        applicationSupportDirectory.appendingPathComponent("Models", isDirectory: true)
    }

    static var importedDirectory: URL {
        modelsDirectory.appendingPathComponent("Imported", isDirectory: true)
    }

    static var engineCacheDirectory: URL {
        cachesDirectory.appendingPathComponent("Engine", isDirectory: true)
    }

    static var resumeDirectory: URL {
        cachesDirectory.appendingPathComponent("Resume", isDirectory: true)
    }

    static var chatStoreURL: URL {
        applicationSupportDirectory.appendingPathComponent("chats.json", isDirectory: false)
    }

    static var importedModelsIndexURL: URL {
        applicationSupportDirectory.appendingPathComponent("imported-models.json", isDirectory: false)
    }

    /// Creates the directory layout and excludes large, re-downloadable files from backup.
    static func prepare() {
        let fm = FileManager.default
        let directories = [applicationSupportDirectory, modelsDirectory, importedDirectory, cachesDirectory, engineCacheDirectory, resumeDirectory]
        for directory in directories {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        excludeFromBackup(modelsDirectory)
        excludeFromBackup(cachesDirectory)
    }

    private static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    // MARK: Catalog model files

    static func catalogDirectory(for modelID: String) -> URL {
        modelsDirectory.appendingPathComponent(modelID, isDirectory: true)
    }

    static func catalogFileURL(modelID: String, fileName: String) -> URL {
        catalogDirectory(for: modelID).appendingPathComponent(fileName, isDirectory: false)
    }

    static func importedFileURL(id: String, originalName: String) -> URL {
        let ext = (originalName as NSString).pathExtension
        let safeExtension = ext.isEmpty ? "litertlm" : ext
        return importedDirectory.appendingPathComponent("\(id).\(safeExtension)", isDirectory: false)
    }

    static func fileURL(for model: LocalModel) -> URL {
        if model.isImported {
            return importedDirectory.appendingPathComponent("\(model.id).litertlm", isDirectory: false)
        }
        return catalogFileURL(modelID: model.id, fileName: model.fileName)
    }

    // MARK: Download helpers

    static func makeTaskDescription(modelID: String, fileName: String) -> String {
        "\(modelID)|\(fileName)"
    }

    static func parseTaskDescription(_ description: String?) -> (modelID: String, fileName: String)? {
        guard let description else { return nil }
        guard let separator = description.firstIndex(of: "|") else { return nil }
        let modelID = String(description[..<separator])
        let fileName = String(description[description.index(after: separator)...])
        guard !modelID.isEmpty, !fileName.isEmpty else { return nil }
        return (modelID, fileName)
    }

    enum InstallResult: Sendable {
        case success(URL)
        case failure(String)
    }

    /// Moves a completed URLSession temporary file into its final location.
    /// Runs synchronously on the URLSession delegate queue, before the temporary
    /// file is removed by the system.
    static func installDownloadedFile(location: URL, modelID: String, fileName: String) -> InstallResult {
        let fm = FileManager.default
        let directory: URL
        let destination: URL
        if modelID.hasPrefix("imported-") {
            directory = importedDirectory
            destination = directory.appendingPathComponent("\(modelID).litertlm", isDirectory: false)
        } else {
            directory = catalogDirectory(for: modelID)
            destination = directory.appendingPathComponent(fileName, isDirectory: false)
        }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            excludeFromBackup(destination)
            return .success(destination)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    static func fileSize(at url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else { return nil }
        return Int64(size)
    }

    static func deleteFile(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func deleteModelFiles(for model: LocalModel) {
        deleteFile(at: fileURL(for: model))
        if !model.isImported {
            deleteFile(at: catalogDirectory(for: model.id))
            clearResumeData(for: model.id)
        }
    }

    // MARK: Resume data

    static func resumeDataURL(for modelID: String) -> URL {
        resumeDirectory.appendingPathComponent("\(modelID).resume", isDirectory: false)
    }

    static func loadResumeData(for modelID: String) -> Data? {
        try? Data(contentsOf: resumeDataURL(for: modelID))
    }

    static func saveResumeData(_ data: Data, for modelID: String) {
        try? FileManager.default.createDirectory(at: resumeDirectory, withIntermediateDirectories: true)
        try? data.write(to: resumeDataURL(for: modelID), options: .atomic)
    }

    static func clearResumeData(for modelID: String) {
        deleteFile(at: resumeDataURL(for: modelID))
    }

    // MARK: Engine caches

    /// Storage currently available for important app data (bytes).
    static func availableStorageBytes(at url: URL = engineCacheDirectory) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]) else { return 0 }
        var capacity = Int64.max
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            capacity = min(capacity, important)
        }
        if let standard = values.volumeAvailableCapacity, standard > 0 {
            capacity = min(capacity, Int64(standard))
        }
        return capacity == .max ? 0 : capacity
    }

    /// Deletes regenerable XNNPACK weight cache files (each can be multiple GB)
    /// and returns the number of bytes reclaimed. LiteRT/XNNPACK aborts the
    /// process if it cannot write one of these cache files, so we reclaim them
    /// before CPU loads when storage is tight.
    @discardableResult
    static func removeXNNPackWeightCaches(in directory: URL = engineCacheDirectory) -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var reclaimed: Int64 = 0
        for url in files where url.lastPathComponent.hasSuffix(".xnnpack_cache") {
            let size = fileSize(at: url) ?? 0
            if (try? fm.removeItem(at: url)) != nil {
                reclaimed += size
            }
        }
        return reclaimed
    }
}
