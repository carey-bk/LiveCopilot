import Foundation

enum AnalysisProcessing: String, Codable, CaseIterable, Identifiable {
    case standard, fast, ultrafast
    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var menuLabel: String {
        switch self {
        case .standard: return "Standard"
        case .fast: return "Fast (2x)"
        case .ultrafast: return "Ultrafast (6x)"
        }
    }
    var wireValue: String { self == .standard ? "default" : rawValue }
}

enum AnalysisReferenceKind: String, Codable { case publicSnapshot, community, estimate }

struct AnalysisConfiguration: Codable, Identifiable {
    let id: Int
    let service: ReasoningService
    let model: String
    let name: String
    let thinking: AnalysisThinking
    let processing: AnalysisProcessing
    let recommended: Bool
    let providerDefault: Bool
    let rank: Int?
    let reason: String
    let limits: String
    let kind: AnalysisReferenceKind
    let ttft: String
    let speed: String
    let firstTokenSeconds: Double?
    let tokensPerSecond: Double?
    let currency: String
    let input: Double
    let output: Double
    let source: String
    let sourceURL: String
    let priceURL: String
    let date: String
    let basis: String
    let presentation: String
    var label: String { name + " · " + thinking.menuName + " · " + processing.name }
}

/// Current onboarding copy supplied on 2026-10-12 supersedes older menu flags
/// for these exact combinations, without changing a provider's default.
struct FeaturedAnalysisConfiguration {
    let service: ReasoningService
    let model: String
    let name: String
    let thinking: AnalysisThinking
    let processing: AnalysisProcessing
    let english: String
    let chinese: String
    /// Processing tier (Standard / Fast) is an OpenAI choice; other providers have no tier to name.
    var title: String {
        let base = name + " · " + thinking.menuName
        return service == .separateOpenAI || service == .sharedOpenAI ? base + " · " + processing.name : base
    }
}

/// Offline, reviewed import of the owner's 58-row CSV. Estimates remain ranges;
/// they are never converted into measurements or first-visible-answer promises.
enum AnalysisConfigurations {
    static let featured: [FeaturedAnalysisConfiguration] = [
        .init(service: .separateOpenAI, model: "gpt-6-sol", name: "GPT-6 Sol", thinking: .disabled, processing: .fast,
              english: "Strong capability with near-instant answers for live interviews.", chinese: "综合能力强，极速首答，适合实时面试与会议。"),
        .init(service: .separateOpenAI, model: "gpt-6-luna", name: "GPT-6 Luna", thinking: .disabled, processing: .fast,
              english: "Fast generation at very low cost, for frequent live questions.", chinese: "高速生成、成本极低，适合高频实时问答。"),
        .init(service: .deepSeek, model: "deepseek-flash", name: "DeepSeek Flash", thinking: .disabled, processing: .standard,
              english: "Excellent Chinese comprehension with balanced speed and value.", chinese: "中文理解出色，速度与性价比兼顾。"),
        .init(service: .glm, model: "glm-5.3-flashx", name: "GLM-5.3 FlashX", thinking: .low, processing: .standard,
              english: "Very fast output, for quickly composing longer answers.", chinese: "生成速度极快，适合需要快速组织长回答的场景。")
    ]
    static let all: [AnalysisConfiguration] = {
        guard let url = Bundle.main.url(forResource: "AnalysisConfigurations", withExtension: "json"),
              let data = try? Data(contentsOf: url), let rows = try? JSONDecoder().decode([AnalysisConfiguration].self, from: data) else { return [] }
        return rows
    }()
    static func route(for service: ReasoningService) -> String? {
        switch service {
        case .sharedOpenAI, .separateOpenAI: return "openai"
        case .anthropic: return "anthropic"
        case .gemini: return "gemini"
        case .deepSeek: return "deepseek"
        case .qwen: return "qwen-cn"
        case .glm: return "glm-cn"
        case .kimi: return "kimi-cn"
        case .volcengine: return "volcengine"
        case .openRouter: return "openrouter"
        case .groq: return "groq"
        case .cerebras: return "cerebras"
        case .siliconFlow: return "siliconflow"
        case .ollama: return "ollama-local"
        case .compatible: return nil
        }
    }
    static func rows(model: String) -> [AnalysisConfiguration] { all.filter { $0.model == model } }
    static func selection(_ settings: AppSettings) -> AnalysisConfiguration? {
        guard let activeRoute = settings.analysisStandardRoute else { return nil }
        let normalizedService: ReasoningService = settings.reasoningService == .sharedOpenAI ? .separateOpenAI : settings.reasoningService
        return all.first {
            $0.service == normalizedService &&
            route(for: $0.service) == activeRoute &&
            $0.model == settings.analysisModel &&
            $0.thinking == settings.analysisThinking &&
            $0.processing == settings.analysisProcessing
        }
    }
    /// Top-level menu models per provider (others appear in the "More models (manual)" submenu).
    private static let topLevelModelIDs: Set<String> = [
        "gpt-6-sol", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna",
        "claude-sonnet-5-5", "claude-haiku-5-5",
        "gemini-3.8-flash", "gemini-4-hydrogen", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-4-neon",
        "deepseek-flash", "deepseek-v4-pro",
        "qwen3.8-flash", "qwen4-max",
        "glm-5.3-flashx", "glm-5.3-flash", "glm-5.3",
        "kimi-k3.1-pro-highspeed", "kimi-k3.1-pro", "kimi-k3", "kimi-k2.6",
        "doubao-seed-2-1-turbo-260628", "doubao-seed-2-1-lite-260915", "doubao-seed-2-1-pro-260915", "doubao-seed-evolving",
        "google/gemini-3.1-flash-lite", "openai/gpt-6-sol", "anthropic/claude-sonnet-5.5", "deepseek/deepseek-v4.1-flash",
        "openai/gpt-oss-120b", "qwen/qwen3.8-27b", "llama-3.3-70b-versatile", "openai/gpt-oss-20b",
        "gpt-oss-120b", "qwen-3.8-27b", "llama-3.3-70b",
        "deepseek-ai/DeepSeek-V4.1-Flash", "zai-org/GLM-5.3-Flash", "Qwen/Qwen3.8-27B",
        "tencent/Hy4-preview", "meituan-longcat/LongCat-2.0",
        "qwen3:8b", "llama3.2:latest", "deepseek-r1:8b"
    ]

    static func recommended(model: String, thinking: AnalysisThinking, processing: AnalysisProcessing) -> Bool {
        if let spec = AnalysisModelCatalog.models.first(where: { $0.id.lowercased() == model.lowercased() }), spec.notSuitableForRealTime {
            return false
        }
        switch model {
        case "gpt-6-sol", "gpt-6.1-terra", "gpt-6-luna":
            return (thinking == .disabled || thinking == .low) && processing != .ultrafast
        case "gpt-6.2-sol", "gpt-6.1-sol":
            return thinking == .low && processing != .ultrafast
        case "claude-sonnet-5-5", "claude-haiku-5-5",
             "gemini-3.8-flash", "gemini-4-hydrogen", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-4-neon",
             "openai/gpt-oss-120b", "openai/gpt-oss-20b", "gpt-oss-120b":
            return thinking == .low && processing == .standard
        case "deepseek-flash", "qwen3.8-flash":
            return (thinking == .disabled || thinking == .low) && processing == .standard
        case "qwen4-max":
            return thinking == .disabled && processing == .standard
        case "glm-5.3-flashx", "glm-5.3-flash", "kimi-k3.1-pro-highspeed":
            return thinking == .low && processing == .standard
        case "kimi-k2.6":
            return (thinking == .disabled || thinking == .enabled) && processing == .standard
        case "kimi-k3.1-pro", "kimi-k3":
            return false
        default:
            if thinking == .modelDefault && processing == .standard { return true }
            return featured.contains { $0.model == model && $0.thinking == thinking && $0.processing == processing } ||
                all.contains { $0.model == model && $0.thinking == thinking && $0.processing == processing && $0.recommended }
        }
    }
    static func modelIsRecommended(_ model: String) -> Bool {
        topLevelModelIDs.contains(model)
    }
    static func processingModes(model: String) -> [AnalysisProcessing] {
        if let catalogModel = AnalysisModelCatalog.models.first(where: { $0.id == model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }) {
            return catalogModel.processingModes
        }
        return AnalysisProcessing.allCases.filter { mode in rows(model: model).contains { $0.processing == mode } }
    }
    static let topFive = all.filter { $0.rank != nil }.sorted { $0.rank! < $1.rank! }
    static func topReason(_ rank: Int, language: AppLanguage) -> String {
        let texts: [(String, String)] = [
            ("Balanced quality and speed", "质量速度最平衡"),
            ("Quick Chinese answers at low cost", "中文快答且成本低"),
            ("Very fast first token, very low cost", "极快首字，费用极低"),
            ("Stronger reasoning for complex technical questions", "复杂技术题质量更高"),
            ("Fast output; verify time to the visible answer", "生成极快，需测首答")
        ]
        guard (1...texts.count).contains(rank) else { return "" }
        return ServiceGuide.text(texts[rank - 1].0, texts[rank - 1].1, language)
    }
}

extension AppSettings {
    var analysisProcessing: AnalysisProcessing {
        get {
            guard isOpenAIAnalysis, AnalysisModelCatalog.processingModes(for: analysisModel, service: reasoningService).contains(openAIProcessing) else { return .standard }
            return openAIProcessing
        }
        set {
            guard isOpenAIAnalysis else { return }
            openAIProcessing = AnalysisModelCatalog.processingModes(for: analysisModel, service: reasoningService).contains(newValue) ? newValue : .standard
        }
    }
}
