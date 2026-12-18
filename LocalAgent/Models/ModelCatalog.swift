import Foundation

// MARK: - Model family & catalog

enum ModelFamily: String, Codable, Hashable, Sendable {
    case gemma
    case qwen
    case custom

    var displayName: String {
        switch self {
        case .gemma: return "Gemma 4"
        case .qwen: return "Qwen3"
        case .custom: return "Imported"
        }
    }

    var iconName: String {
        switch self {
        case .gemma: return "sparkles"
        case .qwen: return "bolt.fill"
        case .custom: return "shippingbox.fill"
        }
    }
}

/// A `.litertlm` model bundle that LocalAgent knows how to download and run.
struct LocalModel: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let shortName: String
    let family: ModelFamily
    let tagline: String
    let details: String
    /// Repository name on Hugging Face, e.g. `litert-community/gemma-4-E2B-it-litert-lm`.
    let repo: String
    let fileName: String
    /// Direct download URL. `nil` for models imported from the Files app.
    let downloadURL: URL?
    /// Exact file size in bytes for catalog models (used to validate downloads).
    let sizeBytes: Int64
    /// Physical RAM class required to load the model comfortably.
    let minRAMGB: Int
    /// Physical RAM class that gives the best experience.
    let recommendedRAMGB: Int
    let defaultContextTokens: Int
    /// Largest KV-cache the published bundle supports. The runtime may report a
    /// different value once inspected; that value always wins.
    let maxContextTokens: Int
    let supportsThinking: Bool
    let supportsTools: Bool
    let isRecommended: Bool

    var isImported: Bool { downloadURL == nil }
    /// The GPU-optimised Gemma 4 exports run on LiteRT-LM's GPU engine with a
    /// 128K context window and cannot fall back to CPU.
    var isGPUOnly: Bool { fileName.lowercased().contains("-gpu") }
    var sizeLabel: String { ModelFormat.bytes(sizeBytes) }
    var contextLabel: String { ModelFormat.context(maxContextTokens) }
    var ramLabel: String { "\(minRAMGB) GB+ RAM" }
    var sourceLabel: String { repo.isEmpty ? "On-device file" : "Hugging Face · \(repo)" }

    /// A copy tagged as imported and pointing at a local file.
    func asImported() -> LocalModel {
        LocalModel(
            id: id, name: name, shortName: shortName, family: family, tagline: tagline,
            details: details, repo: repo, fileName: fileName, downloadURL: downloadURL,
            sizeBytes: sizeBytes, minRAMGB: minRAMGB, recommendedRAMGB: recommendedRAMGB,
            defaultContextTokens: defaultContextTokens, maxContextTokens: maxContextTokens,
            supportsThinking: supportsThinking, supportsTools: supportsTools,
            isRecommended: isRecommended
        )
    }
}

enum ModelFormat {
    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: value)
    }

    static func context(_ tokens: Int) -> String {
        if tokens >= 1024 && tokens % 1024 == 0 {
            return "\(tokens / 1024)K"
        }
        return "\(tokens)"
    }

    static func tokens(_ count: Int) -> String {
        if count >= 1000 {
            let value = Double(count) / 1000.0
            return String(format: value >= 10 ? "%.0fK" : "%.1fK", value)
        }
        return "\(count)"
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "—" }
        return "\(bytes(Int64(bytesPerSecond)))/s"
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "—" }
        let total = Int(seconds.rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

enum ModelCatalog {
    /// Curated, tool-capable `.litertlm` bundles. Every entry is public and ungated
    /// on Hugging Face and runs through Google's LiteRT-LM Swift runtime.
    static let builtIn: [LocalModel] = [
        LocalModel(
            id: "gemma-4-e2b",
            name: "Gemma 4 E2B",
            shortName: "Gemma 4 E2B",
            family: .gemma,
            tagline: "The sweet spot for on-device agents.",
            details: "Google's efficient 2B-active model with native tool calling, thinking mode and a 128K-capable architecture. The mobile bundle tops out at 32K context, which is the best balance of speed, memory and agentic quality on a modern iPhone.",
            repo: "litert-community/gemma-4-E2B-it-litert-lm",
            fileName: "gemma-4-E2B-it.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm?download=true"),
            sizeBytes: 2_481_831_936,
            minRAMGB: 6,
            recommendedRAMGB: 8,
            defaultContextTokens: 16_384,
            maxContextTokens: 32_768,
            supportsThinking: true,
            supportsTools: true,
            isRecommended: true
        ),
        LocalModel(
            id: "gemma-4-e4b",
            name: "Gemma 4 E4B",
            shortName: "Gemma 4 E4B",
            family: .gemma,
            tagline: "Deeper reasoning when memory allows.",
            details: "The larger Gemma 4 with stronger reasoning and more reliable multi-step tool use. Best on iPhones and iPads with 12 GB of RAM; it can run on 8 GB devices with a smaller context window and other apps closed.",
            repo: "litert-community/gemma-4-E4B-it-litert-lm",
            fileName: "gemma-4-E4B-it.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/main/gemma-4-E4B-it.litertlm?download=true"),
            sizeBytes: 3_486_040_064,
            minRAMGB: 8,
            recommendedRAMGB: 12,
            defaultContextTokens: 8_192,
            maxContextTokens: 32_768,
            supportsThinking: true,
            supportsTools: true,
            isRecommended: false
        ),
        LocalModel(
            id: "gemma-4-e2b-128k",
            name: "Gemma 4 E2B 128K",
            shortName: "Gemma 4 E2B 128K",
            family: .gemma,
            tagline: "The full 128K context window, powered by Metal.",
            details: "The GPU-optimised Gemma 4 E2B export that unlocks a 128K-token context window on a physical iPhone or iPad. Ideal for long research sessions and big transcripts. It requires the Metal GPU and a larger memory budget than the standard 32K edition; start with 8K–16K context and raise it as needed.",
            repo: "litert-community/gemma-4-E2B-it-litert-lm",
            fileName: "gemma-4-E2B-it-gpu.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it-gpu.litertlm?download=true"),
            sizeBytes: 2_386_877_044,
            minRAMGB: 8,
            recommendedRAMGB: 12,
            defaultContextTokens: 16_384,
            maxContextTokens: 131_072,
            supportsThinking: true,
            supportsTools: true,
            isRecommended: false
        ),
        LocalModel(
            id: "gemma-4-e4b-128k",
            name: "Gemma 4 E4B 128K",
            shortName: "Gemma 4 E4B 128K",
            family: .gemma,
            tagline: "Deeper reasoning with room to roam: 128K tokens.",
            details: "The GPU-optimised Gemma 4 E4B export with a 128K-token context window. Best for high-memory iPhones and iPads doing long, multi-step research. Requires the Metal GPU and at least 12 GB of RAM; start with a modest context window and increase it for demanding sessions.",
            repo: "litert-community/gemma-4-E4B-it-litert-lm",
            fileName: "gemma-4-E4B-it-gpu.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/main/gemma-4-E4B-it-gpu.litertlm?download=true"),
            sizeBytes: 3_357_796_980,
            minRAMGB: 12,
            recommendedRAMGB: 16,
            defaultContextTokens: 8_192,
            maxContextTokens: 131_072,
            supportsThinking: true,
            supportsTools: true,
            isRecommended: false
        ),
        LocalModel(
            id: "qwen3-0.6b",
            name: "Qwen3 0.6B",
            shortName: "Qwen3 0.6B",
            family: .qwen,
            tagline: "Featherweight. Ready in a moment.",
            details: "A tiny 0.34 GB Qwen3 bundle that fits almost any iPhone. Great for quick questions, offline use and trying out the app. Small models are less dependable at long, multi-step web research than Gemma 4.",
            repo: "litert-community/Qwen3-0.6B",
            fileName: "Qwen3-0.6B_dynamic_wi4b32_afp32.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/Qwen3-0.6B/resolve/main/Qwen3-0.6B_dynamic_wi4b32_afp32.litertlm?download=true"),
            sizeBytes: 343_490_560,
            minRAMGB: 4,
            recommendedRAMGB: 6,
            defaultContextTokens: 8_192,
            maxContextTokens: 32_768,
            supportsThinking: true,
            supportsTools: true,
            isRecommended: false
        ),
        LocalModel(
            id: "qwen3-1.7b",
            name: "Qwen3 1.7B",
            shortName: "Qwen3 1.7B",
            family: .qwen,
            tagline: "Compact reasoning with a Qwen punch.",
            details: "A 0.98 GB INT4 Qwen3 bundle with thinking mode and tool calling. A strong alternative to Gemma 4 when you want a different model family or a smaller download than 2.5 GB.",
            repo: "litert-community/Qwen3-1.7B",
            fileName: "Qwen3-1.7B_dynamic_wi4b32_afp32.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/Qwen3-1.7B/resolve/main/Qwen3-1.7B_dynamic_wi4b32_afp32.litertlm?download=true"),
            sizeBytes: 977_184_032,
            minRAMGB: 6,
            recommendedRAMGB: 8,
            defaultContextTokens: 8_192,
            maxContextTokens: 32_768,
            supportsThinking: true,
            supportsTools: true,
            isRecommended: false
        )
    ]

    static func model(withID id: String) -> LocalModel? {
        builtIn.first { $0.id == id }
    }
}

// MARK: - Device compatibility

struct ModelCompatibility: Equatable {
    let isIdeal: Bool
    /// Advisory shown in the UI. LocalAgent never blocks a download or load
    /// because of memory heuristics — the user is free to try any model.
    let warning: String?
    /// True when the advisory is a strong caution (e.g. below minimum RAM or a
    /// GPU-only bundle on the Simulator), false for mild notes.
    let isSevere: Bool

    var message: String { warning ?? "Fits this device comfortably." }
}

enum DeviceCapabilities {
    static var physicalMemoryBytes: UInt64 {
        ProcessInfo.processInfo.physicalMemory
    }

    static var physicalMemoryGB: Double {
        Double(physicalMemoryBytes) / 1_073_741_824.0
    }

    static var physicalMemoryLabel: String {
        let rounded = (physicalMemoryGB * 2).rounded() / 2
        if rounded == rounded.rounded() {
            return String(format: "%.0f GB", rounded)
        }
        return String(format: "%.1f GB", rounded)
    }

    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    static var chipLabel: String {
        if isSimulator { return "Simulator" }
        #if arch(arm64)
        return "Apple silicon"
        #else
        return "Device"
        #endif
    }

    static func compatibility(for model: LocalModel) -> ModelCompatibility {
        let ram = physicalMemoryGB
        // iOS does not always report the full marketed RAM figure. Give a
        // half-gigabyte of tolerance so a 6 GB phone is not treated as 5.6 GB.
        let effectiveRAM = ram + 0.5
        if isSimulator {
            if model.isGPUOnly {
                return ModelCompatibility(
                    isIdeal: false,
                    warning: "This GPU-only bundle needs a physical iPhone or iPad with Metal. You can download it, but the Simulator cannot load it.",
                    isSevere: true
                )
            }
            return ModelCompatibility(
                isIdeal: false,
                warning: "The Simulator runs CPU-only and slowly. A physical iPhone is recommended.",
                isSevere: false
            )
        }
        if effectiveRAM < Double(model.minRAMGB) {
            return ModelCompatibility(
                isIdeal: false,
                warning: "Needs about \(model.minRAMGB) GB RAM; this device reports \(physicalMemoryLabel). You can still download and try it, but it may run out of memory.",
                isSevere: true
            )
        }
        if effectiveRAM < Double(model.recommendedRAMGB) {
            return ModelCompatibility(
                isIdeal: false,
                warning: "Runs on this \(physicalMemoryLabel) device. Close other apps for the best experience.",
                isSevere: false
            )
        }
        return ModelCompatibility(isIdeal: true, warning: nil, isSevere: false)
    }
}
