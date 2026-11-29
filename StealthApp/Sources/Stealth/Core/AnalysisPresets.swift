import Foundation

enum AnalysisThinking: String, Codable, CaseIterable, Identifiable {
    case modelDefault, disabled, enabled, low, medium, high, xhigh, max
    var id: String { rawValue }
    var label: String {
        switch self {
        case .modelDefault: return "Model default"
        case .disabled: return "Off (faster)"
        case .enabled: return "On (more thinking)"
        case .low: return "Low (faster)"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "Xhigh"
        case .max: return "Maximum"
        }
    }
    var effort: String? {
        switch self {
        case .modelDefault, .disabled, .enabled: return nil
        default: return rawValue
        }
    }
}

/// Connection settings only. Each provider and endpoint has its own credential identity.
struct AnalysisConnection: Codable, Equatable {
    var baseURL: String
    var model: String
    var thinking = AnalysisThinking.modelDefault
    func endpoint(allowInsecureLocal: Bool = false) throws -> URL {
        try ServiceEndpoint.make(baseURL: baseURL, path: "chat/completions", allowInsecureLocal: allowInsecureLocal)
    }
    static let qwen = recommended(.qwen, baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1")
    static let glm = recommended(.glm, baseURL: "https://open.bigmodel.cn/api/paas/v4")
    static let kimi = recommended(.kimi, baseURL: "https://api.moonshot.cn/v1")
    static let gemini = recommended(.gemini, baseURL: "https://generativelanguage.googleapis.com/v1beta/openai/")
    static let openRouter = recommended(.openRouter, baseURL: "https://openrouter.ai/api/v1")
    static let groq = recommended(.groq, baseURL: "https://api.groq.com/openai/v1")
    static let cerebras = recommended(.cerebras, baseURL: "https://api.cerebras.ai/v1")
    static let ollama = recommended(.ollama, baseURL: "http://localhost:11434/v1")
    static let volcengine = recommended(.volcengine, baseURL: "https://ark.cn-beijing.volces.com/api/v3")
    static let siliconFlow = recommended(.siliconFlow, baseURL: "https://api.siliconflow.cn/v1")
    private static func recommended(_ service: ReasoningService, baseURL: String) -> Self {
        let model = AnalysisModelCatalog.recommended(for: service)!
        return .init(baseURL: baseURL, model: model.id, thinking: model.recommendedThinking)
    }
}

struct AnalysisRegionOption: Identifiable, Equatable {
    let id: String
    let baseURL: String
    let titleEN: String
    let titleZH: String
    func title(_ language: AppLanguage) -> String { ServiceGuide.text(titleEN, titleZH, language) }
}

extension ReasoningService {
    var isPreset: Bool {
        switch self {
        case .qwen, .glm, .kimi, .gemini, .openRouter, .groq, .cerebras, .ollama, .volcengine, .siliconFlow:
            return true
        case .sharedOpenAI, .separateOpenAI, .anthropic, .deepSeek, .compatible:
            return false
        }
    }
    var usesOpenSourceThinkingCaveat: Bool {
        switch self {
        case .deepSeek, .qwen, .glm, .kimi, .volcengine, .groq, .cerebras, .siliconFlow, .ollama:
            return true
        default:
            return false
        }
    }
    var regionOptions: [AnalysisRegionOption] {
        switch self {
        case .qwen:
            return [
                .init(id: "cn", baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", titleEN: "China (Beijing)", titleZH: "中国大陆（北京）"),
                .init(id: "intl", baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", titleEN: "International (Singapore)", titleZH: "国际（新加坡）")
            ]
        case .glm:
            return [
                .init(id: "cn", baseURL: "https://open.bigmodel.cn/api/paas/v4", titleEN: "China (BigModel)", titleZH: "中国大陆（智谱 BigModel）"),
                .init(id: "intl", baseURL: "https://api.z.ai/api/paas/v4", titleEN: "International (Z.ai)", titleZH: "国际（Z.ai）")
            ]
        case .kimi:
            return [
                .init(id: "cn", baseURL: "https://api.moonshot.cn/v1", titleEN: "China (.cn)", titleZH: "中国大陆（.cn）"),
                .init(id: "intl", baseURL: "https://api.moonshot.ai/v1", titleEN: "International (.ai)", titleZH: "国际（.ai）")
            ]
        default:
            return []
        }
    }
    func availableThinkingModes(for model: String) -> [AnalysisThinking] {
        AnalysisModelCatalog.model(model, service: self)?.modes ?? [.modelDefault]
    }
    func defaultThinking(for model: String) -> AnalysisThinking {
        AnalysisModelCatalog.model(model, service: self)?.recommendedThinking ?? .modelDefault
    }
    func normalizedThinking(_ thinking: AnalysisThinking, model: String) -> AnalysisThinking {
        AnalysisModelCatalog.normalized(thinking, model: model, service: self)
    }
    var pricingURL: String? {
        switch self {
        case .sharedOpenAI, .separateOpenAI: return "https://developers.openai.com/api/docs/models"
        case .anthropic: return "https://platform.claude.com/docs/en/models/overview"
        case .gemini: return "https://ai.google.dev/gemini-api/docs/pricing"
        case .deepSeek: return "https://api-docs.deepseek.com/quick_start/pricing/"
        case .qwen: return "https://help.aliyun.com/zh/model-studio/model-pricing"
        case .glm: return "https://bigmodel.cn/pricing"
        case .kimi: return "https://platform.kimi.com/docs/pricing/chat"
        case .volcengine: return "https://www.volcengine.com/docs/82379/1544106"
        case .openRouter: return "https://openrouter.ai/models"
        case .groq: return "https://groq.com/pricing"
        case .cerebras: return "https://www.cerebras.ai/pricing"
        case .siliconFlow: return "https://cloud.siliconflow.cn/models"
        case .ollama: return "https://ollama.com/library"
        case .compatible: return nil
        }
    }
    var configurationURL: String? {
        switch self {
        case .gemini: return "https://ai.google.dev/gemini-api/docs/openai"
        case .qwen: return "https://www.alibabacloud.com/help/en/model-studio/compatibility-of-openai-with-dashscope"
        case .glm: return "https://docs.bigmodel.cn/cn/guide/models/vlm/glm-5.3-flash"
        case .kimi: return "https://platform.kimi.com/docs/guide/kimi-k3-1-pro-quickstart"
        case .volcengine: return "https://www.volcengine.com/docs/82379/1330626"
        case .openRouter: return "https://openrouter.ai/docs/quickstart"
        case .groq: return "https://console.groq.com/docs/models"
        case .cerebras: return "https://inference-docs.cerebras.ai/models/overview"
        case .siliconFlow: return "https://docs.siliconflow.cn"
        case .ollama: return "https://github.com/ollama/ollama/blob/main/docs/openai.md"
        default: return nil
        }
    }
}

extension AppSettings {
    /// Explicit UI selection only: loading saved preferences must preserve the user's effort.
    mutating func selectAnalysisService(_ service: ReasoningService) {
        guard reasoningService != service else { return }
        reasoningService = service // Per-provider model and effort are already persisted independently.
    }
    mutating func selectAnalysisModel(_ model: String) {
        guard analysisModel != model else { return }
        switch reasoningService {
        case .sharedOpenAI, .separateOpenAI: reasoningModel = model
        case .anthropic: anthropicModel = model
        case .deepSeek: deepSeekModel = model
        case _ where reasoningService.isPreset: presetConnection?.model = model
        case .compatible: compatibleModel = model
        default: break
        }
        resetAnalysisEffort()
    }
    private mutating func resetAnalysisEffort() {
        analysisThinking = reasoningService.defaultThinking(for: analysisModel)
    }
    var selectedAnalysisRegion: AnalysisRegionOption? {
        guard let endpoint = try? presetConnection?.endpoint(allowInsecureLocal: reasoningService.allowsLocalHTTP) else { return nil }
        return reasoningService.regionOptions.first { option in
            (try? ServiceEndpoint.make(baseURL: option.baseURL, path: "chat/completions")) == endpoint
        }
    }
    /// Switches only the endpoint region while preserving the chosen model and thinking mode.
    /// Keychain credentials remain isolated per endpoint automatically.
    mutating func selectAnalysisRegion(_ option: AnalysisRegionOption) {
        guard reasoningService.regionOptions.contains(option) else { return }
        presetConnection?.baseURL = option.baseURL
    }
    /// One-click migration from a deprecated model (e.g. Kimi K2.6 -> Kimi K3.1 Pro).
    /// Keeps the user's endpoint and Keychain credential untouched.
    mutating func migrateDeprecatedAnalysisModel() {
        guard let target = AnalysisModelCatalog.model(analysisModel, service: reasoningService)?.migrationTargetModelID else { return }
        selectAnalysisModel(target)
    }
    var presetConnection: AnalysisConnection? {
        get {
            switch reasoningService {
            case .qwen: return qwenConnection
            case .glm: return glmConnection
            case .kimi: return kimiConnection
            case .gemini: return geminiConnection
            case .openRouter: return openRouterConnection
            case .groq: return groqConnection
            case .cerebras: return cerebrasConnection
            case .ollama: return ollamaConnection
            case .volcengine: return volcengineConnection
            case .siliconFlow: return siliconFlowConnection
            default: return nil
            }
        }
        set {
            guard let value = newValue else { return }
            switch reasoningService {
            case .qwen: qwenConnection = value
            case .glm: glmConnection = value
            case .kimi: kimiConnection = value
            case .gemini: geminiConnection = value
            case .openRouter: openRouterConnection = value
            case .groq: groqConnection = value
            case .cerebras: cerebrasConnection = value
            case .ollama: ollamaConnection = value
            case .volcengine: volcengineConnection = value
            case .siliconFlow: siliconFlowConnection = value
            default: break
            }
        }
    }
}

enum OverlayTypography {
    static let range = 11.0...28.0
    static func clamped(_ value: Double, fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }
}
