import Foundation

enum ModelKind: String, Sendable, CaseIterable {
    case llm
    case embedding
}

struct ModelSpec: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let filename: String
    let downloadURL: URL
    let expectedSizeBytes: Int64
    let contextLabel: String
    let aneCoverage: String
    let inputs: String
    let kind: ModelKind
    let supports32K: Bool

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: expectedSizeBytes, countStyle: .file)
    }

    static let all: [ModelSpec] = [
        ModelSpec(
            id: "gemma-4-e2b-4k",
            name: "Gemma 4 E2B (4K)",
            subtitle: "Fastest initial compile (~27s on M4). Best default for chat, vision, and audio.",
            filename: "gemma-4-E2B-it_coreai_4k.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it_coreai_4k.litertlm")!,
            expectedSizeBytes: 3_193_123_456,
            contextLabel: "4K tokens",
            aneCoverage: "Text decoder & drafter on ANE (Vision: GPU, Audio: CPU)",
            inputs: "Text, Image, Audio",
            kind: .llm,
            supports32K: false
        ),
        ModelSpec(
            id: "gemma-4-e2b-32k",
            name: "Gemma 4 E2B (4K–32K)",
            subtitle: "Scales up to 32K context across 5 buckets (~149s initial compile on M4).",
            filename: "gemma-4-E2B-it_coreai_4k_32k.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it_coreai_4k_32k.litertlm")!,
            expectedSizeBytes: 3_200_000_000,
            contextLabel: "Up to 32K tokens",
            aneCoverage: "Text decoder & drafter on ANE (Vision: GPU, Audio: CPU)",
            inputs: "Text, Image, Audio",
            kind: .llm,
            supports32K: true
        ),
        ModelSpec(
            id: "embeddinggemma-2",
            name: "EmbeddingGemma 2 (740M)",
            subtitle: "768-dim L2-normalized multimodal embeddings for text, image, and audio.",
            filename: "embeddinggemma-2-740m_coreai.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/embeddinggemma-2-740m-litert-lm/resolve/main/embeddinggemma-2-740m_coreai.litertlm")!,
            expectedSizeBytes: 490_000_000,
            contextLabel: "768-dim vector",
            aneCoverage: "Whole model on ANE",
            inputs: "Text, Image, Audio",
            kind: .embedding,
            supports32K: false
        )
    ]
}

enum SidebarSection: String, CaseIterable, Identifiable {
    case setup = "Setup"
    case models = "Models"
    case playground = "Playground"
    case backgroundJobs = "Background Jobs"
    case embeddings = "Embeddings Server"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .setup: return "wrench.and.screwdriver"
        case .models: return "square.stack.3d.down.right"
        case .playground: return "bubble.left.and.text.bubble.right"
        case .backgroundJobs: return "bolt.badge.clock"
        case .embeddings: return "point.3.connected.trianglepath.dotted"
        }
    }
}

struct DownloadProgress: Sendable {
    var bytesWritten: Int64
    var totalBytes: Int64
    var bytesPerSecond: Double

    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(bytesWritten) / Double(totalBytes)))
    }
}

struct ChatAttachment: Identifiable, Hashable, Sendable {
    let id = UUID()
    let url: URL

    var filename: String { url.lastPathComponent }

    var isAudio: Bool {
        ["wav", "mp3", "m4a", "flac", "ogg"].contains(url.pathExtension.lowercased())
    }
}

struct ChatMessage: Identifiable, Sendable {
    enum Role: Sendable {
        case user
        case assistant
        case system
    }

    let id = UUID()
    let role: Role
    var text: String
    let attachments: [ChatAttachment]
    let timestamp: Date
    var durationSeconds: Double?
}

struct EnvironmentStatus: Sendable {
    var architecture: String = ""
    var isAppleSilicon: Bool = false
    var macOSVersionString: String = ""
    var macOSMajorVersion: Int = 0
    var meetsMacOSRequirement: Bool = false

    var uvPath: String? = nil
    var uvSource: String? = nil
    var pythonPath: String? = nil
    var pythonVersion: String? = nil
    var isManagedPython: Bool = false

    var venvExists: Bool = false
    var litertCLIPath: String? = nil
    var dispatchLibDir: String? = nil

    var isReadyForInference: Bool {
        isAppleSilicon && meetsMacOSRequirement && venvExists && litertCLIPath != nil && dispatchLibDir != nil
    }
}
