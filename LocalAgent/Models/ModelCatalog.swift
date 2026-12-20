import Foundation

// MARK: - Model family & catalog

enum ModelFamily: String, Codable, Hashable, Sendable {
    case gemma
    case bonsai
    case qwen
    case custom

    var displayName: String {
        switch self {
        case .gemma: return "Gemma"
        case .bonsai: return "Ternary Bonsai"
        case .qwen: return "Qwen"
        case .custom: return "Imported"
        }
    }

    var iconName: String {
        switch self {
        case .gemma: return "sparkles"
        case .bonsai: return "leaf.fill"
        case .qwen: return "bolt.fill"
        case .custom: return "shippingbox.fill"
        }
    }

    /// Brand artwork bundled in Assets.xcassets for preset model families.
    var iconAssetName: String? {
        switch self {
        case .gemma: return "GemmaIcon"
        case .bonsai: return "BonsaiIcon"
        case .qwen: return "QwenIcon"
        case .custom: return nil
        }
    }

    var usesTemplateIcon: Bool {
        self == .bonsai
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

    /// Imported models (from Files or a Hugging Face link) use the custom
    /// family and are stored flat in the Imported directory.
    var isImported: Bool { family == .custom }
    /// The GPU-optimised Gemma 4 exports run on LiteRT-LM's GPU engine with a
    /// 128K context window and cannot fall back to CPU.
    var isGPUOnly: Bool { fileName.lowercased().contains("-gpu") }
    /// Experimental bundles are hosted under the repository's `experimental/`
    /// folder. Imported models downloaded from that path are tagged too.
    var isExperimental: Bool {
        downloadURL?.path.contains("/experimental/") == true
    }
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
            tagline: "Best all-rounder",
            details: "Google's efficient 2B-active model with native tool calling, thinking mode and a context window you can set anywhere from 1K to 128K tokens in its own settings. This is the GPU-optimised LiteRT-LM export, so it needs Metal on a physical iPhone or iPad. 16K is the default for a fast, light start.",
            repo: "litert-community/gemma-4-E2B-it-litert-lm",
            fileName: "gemma-4-E2B-it-gpu.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it-gpu.litertlm?download=true"),
            sizeBytes: 2_386_877_044,
            minRAMGB: 6,
            recommendedRAMGB: 8,
            defaultContextTokens: 16_384,
            maxContextTokens: 131_072,
            supportsThinking: true,
            supportsTools: true,
            isRecommended: true
        ),
        LocalModel(
            id: "gemma-4-e4b",
            name: "Gemma 4 E4B",
            shortName: "Gemma 4 E4B",
            family: .gemma,
            tagline: "Strong reasoning",
            details: "The larger Gemma 4 with stronger reasoning and more reliable multi-step tool use. Its context window is adjustable from 1K to 128K tokens in this model's settings. This is the GPU-optimised LiteRT-LM export, so it needs Metal on a physical iPhone or iPad; 8K is the default for a safe first load on 8 GB devices.",
            repo: "litert-community/gemma-4-E4B-it-litert-lm",
            fileName: "gemma-4-E4B-it-gpu.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/main/gemma-4-E4B-it-gpu.litertlm?download=true"),
            sizeBytes: 3_357_796_980,
            minRAMGB: 8,
            recommendedRAMGB: 12,
            defaultContextTokens: 8_192,
            maxContextTokens: 131_072,
            supportsThinking: true,
            supportsTools: true,
            isRecommended: false
        ),
        LocalModel(
            id: "bonsai-2-9b-8k",
            name: "Ternary Bonsai 2 9B",
            shortName: "Bonsai 2 9B",
            family: .bonsai,
            tagline: "Efficient 9B reasoning",
            details: "A text-only Qwen3.5-9B-based ternary MTP model quantized to INT2 per-channel with fp32 activations and an 8K context window. It includes an INT8 multi-token-prediction drafter and thinking mode; tool calling is not supported by the bundle. The publisher verified CPU inference with LiteRT-LM 0.21.0; GPU behavior is untested.",
            repo: "dwnw/Ternary-Bonsai-2-9B-litert-lm",
            fileName: "Ternary-Bonsai-2-9B-MTP-int2pc-8k-fp32act.litertlm",
            downloadURL: URL(string: "https://huggingface.co/dwnw/Ternary-Bonsai-2-9B-litert-lm/resolve/main/Ternary-Bonsai-2-9B-MTP-int2pc-8k-fp32act.litertlm?download=true"),
            sizeBytes: 3_668_901_888,
            minRAMGB: 6,
            recommendedRAMGB: 8,
            defaultContextTokens: 8_192,
            maxContextTokens: 8_192,
            supportsThinking: true,
            supportsTools: false,
            isRecommended: false
        ),
        LocalModel(
            id: "bonsai-2-9b-32k-sdpa",
            name: "Ternary Bonsai 2 9B SDPA",
            shortName: "Bonsai 2 9B SDPA",
            family: .bonsai,
            tagline: "Experimental 32K context",
            details: "Experimental text-only INT2 build with INT2 embeddings, fp16 activations and fused SDPA attention, with a dynamic context window up to 32K tokens. Thinking mode is included; tool calling is not supported by the bundle. The publisher verified CPU inference with LiteRT-LM 0.21.0 but did not test GPU or iOS; if GPU loading fails, switch to CPU and keep context modest to avoid memory pressure.",
            repo: "dwnw/Ternary-Bonsai-2-9B-litert-lm",
            fileName: "Ternary-Bonsai-2-9B-text-int2all-32k-sdpa-fp16.litertlm",
            downloadURL: URL(string: "https://huggingface.co/dwnw/Ternary-Bonsai-2-9B-litert-lm/resolve/main/experimental/Ternary-Bonsai-2-9B-text-int2all-32k-sdpa-fp16.litertlm?download=true"),
            sizeBytes: 2_394_816_512,
            minRAMGB: 6,
            recommendedRAMGB: 8,
            defaultContextTokens: 8_192,
            maxContextTokens: 32_768,
            supportsThinking: true,
            supportsTools: false,
            isRecommended: false
        ),
        LocalModel(
            id: "qwen3-0.6b",
            name: "Qwen3 0.6B",
            shortName: "Qwen3 0.6B",
            family: .qwen,
            tagline: "Fast and lightweight",
            details: "A tiny 0.34 GB Qwen3 bundle that fits almost any iPhone and can run on CPU or GPU. Its context window is adjustable from 1K up to the bundle's maximum in this model's settings. Small models are less dependable at long, multi-step web research than Gemma 4.",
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
            tagline: "Compact reasoning",
            details: "A 0.98 GB INT4 Qwen3 bundle with thinking mode, tool calling and an adjustable context window in this model's settings. A strong alternative to Gemma 4 when you want a different model family or a smaller download.",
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
