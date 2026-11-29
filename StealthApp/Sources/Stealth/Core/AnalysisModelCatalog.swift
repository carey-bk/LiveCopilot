import Foundation

/// Per-model wire format for optional thinking / reasoning parameters.
enum ThinkingWireStyle: Equatable {
    case responsesEffort
    case anthropicAdaptive
    case deepSeekToggleAndEffort
    case qwenToggleAndEffort
    case glmToggleAndEffort
    case kimiToggleOnly
    case kimiEffortOnly
}

/// Shared by onboarding, Settings and the request factory. Unknown IDs receive no
/// optional reasoning parameters. Capability sources checked 2026-11-28.
struct AnalysisModel: Identifiable, Equatable {
    let id: String
    let name: String
    let service: ReasoningService
    let modes: [AnalysisThinking]
    let recommendedThinking: AnalysisThinking
    let processingModes: [AnalysisProcessing]
    let wireStyle: ThinkingWireStyle
    let thinkingAliases: [AnalysisThinking: AnalysisThinking]
    var deprecationNoticeEN: String? = nil
    var deprecationNoticeZH: String? = nil
    var migrationTargetModelID: String? = nil
    /// Heavy reasoning models whose latency does not meet real-time Q&A targets.
    var notSuitableForRealTime: Bool = false

    var canDisableThinking: Bool { modes.contains(.disabled) }
    var supportsFastProcessing: Bool { processingModes.contains(.fast) }
    func deprecationNotice(_ language: AppLanguage) -> String? {
        guard let en = deprecationNoticeEN, let zh = deprecationNoticeZH else { return nil }
        return ServiceGuide.text(en, zh, language)
    }
    func menuLabel(_ language: AppLanguage) -> String {
        if deprecationNoticeEN != nil {
            return name + ServiceGuide.text(" (Retiring soon)", "（即将停服）", language)
        }
        return name
    }
}

enum AnalysisModelCatalog {
    static let models: [AnalysisModel] = [
        // OpenAI (top-level: 6 Sol, 6.2 Sol, 6.1 Terra, 6 Luna; submenu: 6.1 Sol, 6 Astra, 6.2 Astra)
        .init(id: "gpt-6-sol", name: "GPT-6 Sol", service: .separateOpenAI,
              modes: [.disabled, .low, .medium, .high, .xhigh, .max], recommendedThinking: .disabled,
              processingModes: [.standard, .fast], wireStyle: .responsesEffort, thinkingAliases: [:]),
        .init(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", service: .separateOpenAI,
              modes: [.low, .medium, .high, .xhigh, .max], recommendedThinking: .low,
              processingModes: [.standard, .fast, .ultrafast], wireStyle: .responsesEffort, thinkingAliases: [:]),
        .init(id: "gpt-6.1-terra", name: "GPT-6.1 Terra", service: .separateOpenAI,
              modes: [.disabled, .low, .medium, .high, .xhigh, .max], recommendedThinking: .disabled,
              processingModes: [.standard, .fast], wireStyle: .responsesEffort, thinkingAliases: [:]),
        .init(id: "gpt-6-luna", name: "GPT-6 Luna", service: .separateOpenAI,
              modes: [.disabled, .low, .medium, .high, .xhigh, .max], recommendedThinking: .disabled,
              processingModes: [.standard, .fast], wireStyle: .responsesEffort, thinkingAliases: [:]),
        .init(id: "gpt-6.1-sol", name: "GPT-6.1 Sol", service: .separateOpenAI,
              modes: [.low, .medium, .high, .xhigh, .max], recommendedThinking: .low,
              processingModes: [.standard, .fast, .ultrafast], wireStyle: .responsesEffort, thinkingAliases: [:]),
        .init(id: "gpt-6-astra", name: "GPT-6 Astra", service: .separateOpenAI,
              modes: [.low, .medium, .high, .xhigh, .max], recommendedThinking: .low,
              processingModes: [.standard, .fast], wireStyle: .responsesEffort, thinkingAliases: [:],
              notSuitableForRealTime: true),
        .init(id: "gpt-6.2-astra", name: "GPT-6.2 Astra", service: .separateOpenAI,
              modes: [.low, .medium, .high, .xhigh, .max], recommendedThinking: .low,
              processingModes: [.standard, .fast, .ultrafast], wireStyle: .responsesEffort, thinkingAliases: [:],
              notSuitableForRealTime: true),

        // Anthropic (Claude)
        .init(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", service: .anthropic,
              modes: [.low, .medium, .high, .xhigh], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .anthropicAdaptive, thinkingAliases: [.max: .xhigh]),
        .init(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", service: .anthropic,
              modes: [.low, .medium, .high, .xhigh], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .anthropicAdaptive, thinkingAliases: [.max: .xhigh]),
        .init(id: "claude-opus-5-5", name: "Claude Opus 5.5", service: .anthropic,
              modes: [.low, .medium, .high, .xhigh], recommendedThinking: .medium,
              processingModes: [.standard], wireStyle: .anthropicAdaptive, thinkingAliases: [.max: .xhigh],
              notSuitableForRealTime: true),

        // DeepSeek
        .init(id: "deepseek-flash", name: "DeepSeek V4.1 Flash 1017", service: .deepSeek,
              modes: [.disabled, .low, .high, .max], recommendedThinking: .disabled,
              processingModes: [.standard], wireStyle: .deepSeekToggleAndEffort,
              thinkingAliases: [.medium: .high, .xhigh: .high]),
        .init(id: "deepseek-v4-pro", name: "DeepSeek V4 Pro", service: .deepSeek,
              modes: [.disabled, .low, .high, .max], recommendedThinking: .disabled,
              processingModes: [.standard], wireStyle: .deepSeekToggleAndEffort,
              thinkingAliases: [.medium: .high, .xhigh: .high],
              notSuitableForRealTime: true),

        // Qwen
        .init(id: "qwen3.8-flash", name: "Qwen3.8 Flash", service: .qwen,
              modes: [.disabled, .low, .medium, .xhigh], recommendedThinking: .disabled,
              processingModes: [.standard], wireStyle: .qwenToggleAndEffort,
              thinkingAliases: [.high: .xhigh, .max: .xhigh]),
        .init(id: "qwen4-max", name: "Qwen4 Max", service: .qwen,
              modes: [.disabled, .low, .high, .xhigh], recommendedThinking: .disabled,
              processingModes: [.standard], wireStyle: .qwenToggleAndEffort,
              thinkingAliases: [.max: .xhigh]),

        // GLM (5.3 series always engages thinking; disabling returns HTTP 400)
        .init(id: "glm-5.3-flashx", name: "GLM-5.3 FlashX", service: .glm,
              modes: [.low, .high, .max], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .glmToggleAndEffort, thinkingAliases: [:]),
        .init(id: "glm-5.3-flash", name: "GLM-5.3 Flash", service: .glm,
              modes: [.low, .high, .max], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .glmToggleAndEffort, thinkingAliases: [:]),
        .init(id: "glm-5.3", name: "GLM-5.3", service: .glm,
              modes: [.low, .high, .max], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .glmToggleAndEffort, thinkingAliases: [:],
              notSuitableForRealTime: true),

        // Kimi
        .init(id: "kimi-k3.1-pro-highspeed", name: "Kimi K3.1 Pro Highspeed", service: .kimi,
              modes: [.low, .high, .max], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .kimiEffortOnly, thinkingAliases: [:]),
        .init(id: "kimi-k3.1-pro", name: "Kimi K3.1 Pro", service: .kimi,
              modes: [.low, .high, .max], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .kimiEffortOnly, thinkingAliases: [:],
              notSuitableForRealTime: true),
        .init(id: "kimi-k3", name: "Kimi K3", service: .kimi,
              modes: [.low, .high, .max], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .kimiEffortOnly, thinkingAliases: [:],
              notSuitableForRealTime: true),
        .init(id: "kimi-k2.6", name: "Kimi K2.6", service: .kimi,
              modes: [.disabled, .enabled], recommendedThinking: .disabled,
              processingModes: [.standard], wireStyle: .kimiToggleOnly,
              thinkingAliases: [.low: .enabled, .medium: .enabled, .high: .enabled, .xhigh: .enabled, .max: .enabled],
              deprecationNoticeEN: "Kimi K2 series is scheduled for retirement at the end of December 2026. Consider migrating to Kimi K3.1 Pro Highspeed.",
              deprecationNoticeZH: "Kimi K2 系列计划于 2026 年 12 月底停服，建议迁移至 Kimi K3.1 Pro Highspeed。",
              migrationTargetModelID: "kimi-k3.1-pro-highspeed",
              notSuitableForRealTime: true)
    ]
    static func models(for service: ReasoningService) -> [AnalysisModel] {
        models.filter { $0.service == (service == .sharedOpenAI ? .separateOpenAI : service) }
    }
    static func model(_ id: String, service: ReasoningService) -> AnalysisModel? {
        models(for: service).first { $0.id == id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    }
    static func processingModes(for id: String, service: ReasoningService) -> [AnalysisProcessing] {
        model(id, service: service)?.processingModes ?? []
    }
    static func recommended(for service: ReasoningService) -> AnalysisModel? {
        switch service {
        case .sharedOpenAI, .separateOpenAI: return model("gpt-6-sol", service: service)
        case .anthropic: return model("claude-sonnet-5-5", service: service)
        case .glm: return model("glm-5.3-flashx", service: service)
        case .kimi: return model("kimi-k3.1-pro-highspeed", service: service)
        default: return models(for: service).first
        }
    }
    static func recommendedProcessing(for service: ReasoningService) -> AnalysisProcessing {
        (service == .sharedOpenAI || service == .separateOpenAI) ? .fast : .standard
    }
    static func normalized(_ value: AnalysisThinking, model id: String, service: ReasoningService) -> AnalysisThinking {
        guard let model = model(id, service: service) else { return .modelDefault }
        if model.modes.contains(value) { return value }
        if let mapped = model.thinkingAliases[value], model.modes.contains(mapped) { return mapped }
        return model.recommendedThinking
    }
    static func normalized(_ value: String, model: String, service: ReasoningService) -> AnalysisThinking {
        var value = value
        if value == "none" { value = "disabled" }
        if value == "minimal", service == .deepSeek || service == .qwen { value = "low" }
        if value == "ultra", service == .deepSeek { value = "max" }
        return normalized(AnalysisThinking(rawValue: value) ?? .modelDefault, model: model, service: service)
    }
    static func description(for service: ReasoningService, language: AppLanguage) -> String {
        let text: (String, String)
        switch service {
        case .sharedOpenAI, .separateOpenAI: text = ("Balanced capability and speed at a low cost, for quick questions and everyday meetings.", "综合能力与速度均衡，成本较低，适合快速问答及日常会议。")
        case .anthropic: text = ("Direct Anthropic Messages API with adaptive thinking; transcripts and retrieved excerpts are sent to Anthropic.", "直连 Anthropic 原生 Messages 接口与自适应思考；发送的转写和检索片段将由 Anthropic 处理。")
        case .deepSeek: text = ("Fast, cost-conscious answers for conversations primarily in Chinese.", "擅长中文对话，输出速度快，适合以中文为主的面试和会议。")
        case .qwen: text = ("Balanced speed, Chinese-language ability and cost for everyday exchanges.", "适合中英文问答与日常交流，兼顾响应速度、中文能力和成本。")
        case .glm: text = ("Faster output than Flash, at a higher price, for longer live answers.", "比普通 Flash 输出更快、价格更高，适合实时生成较长回答。")
        case .kimi: text = ("For complex questions with adaptive highspeed output.", "适合复杂理解与深度回答，默认采用高速输出通道。")
        case .compatible: text = ("Use the model ID and endpoint supplied by your service.", "使用服务商提供的模型 ID 与接口地址。")
        }
        return ServiceGuide.text(text.0, text.1, language)
    }
    static func tags(for service: ReasoningService, language: AppLanguage) -> String {
        let text: (String, String)
        switch service {
        case .sharedOpenAI, .separateOpenAI: text = ("Technical quality · Fast response", "技术质量 · 快速响应")
        case .anthropic: text = ("High answer quality · Adaptive thinking", "高回答质量 · 自适应思考")
        case .deepSeek: text = ("Chinese-friendly · Low cost", "中文友好 · 低成本")
        case .qwen: text = ("Chinese-friendly · Balanced", "中文友好 · 稳定均衡")
        case .glm: text = ("Fast output · Live conversations", "高速输出 · 实时优先")
        case .kimi: text = ("Complex questions · Highspeed", "复杂问答 · 高速输出")
        case .compatible: text = ("Custom connection", "自定义连接")
        }
        return ServiceGuide.text(text.0, text.1, language)
    }
}

extension AnalysisThinking {
    var isAdvanced: Bool { [.medium, .high, .xhigh, .max].contains(self) }
    var menuName: String {
        switch self {
        case .disabled: return "Off"
        case .enabled: return "On"
        case .modelDefault: return "Default"
        default: return rawValue == "xhigh" ? "Xhigh" : rawValue.capitalized
        }
    }
    var referenceKey: String { self == .disabled ? "none" : rawValue }
    func displayName(_ language: AppLanguage) -> String {
        switch self {
        case .modelDefault: return ServiceGuide.text("Model default", "模型默认", language)
        case .disabled: return ServiceGuide.text("Off", "Off · 关闭思考", language)
        case .enabled: return ServiceGuide.text("On", "On · 开启思考", language)
        default: return rawValue == "xhigh" ? "Xhigh" : rawValue.capitalized
        }
    }
}

extension AppSettings {
    var analysisThinking: AnalysisThinking {
        get {
            switch reasoningService {
            case .sharedOpenAI, .separateOpenAI: return AnalysisModelCatalog.normalized(reasoningEffort, model: analysisModel, service: reasoningService)
            case .anthropic: return AnalysisModelCatalog.normalized(anthropicEffort, model: analysisModel, service: reasoningService)
            case .deepSeek: return AnalysisModelCatalog.normalized(deepSeekEffort, model: analysisModel, service: reasoningService)
            case .qwen, .glm, .kimi: return reasoningService.normalizedThinking(presetConnection!.thinking, model: analysisModel)
            case .compatible: return .modelDefault
            }
        }
        set {
            let mode = AnalysisModelCatalog.normalized(newValue, model: analysisModel, service: reasoningService)
            switch reasoningService {
            case .sharedOpenAI, .separateOpenAI: reasoningEffort = mode == .modelDefault ? "" : mode.referenceKey
            case .anthropic: anthropicEffort = mode == .modelDefault ? "" : mode.referenceKey
            case .deepSeek: deepSeekEffort = mode == .modelDefault ? "" : mode.referenceKey
            case .qwen, .glm, .kimi: presetConnection?.thinking = mode
            case .compatible: break
            }
        }
    }
    var usesRecommendedAnalysis: Bool {
        guard let model = AnalysisModelCatalog.recommended(for: reasoningService) else { return false }
        let expectedProcessing = AnalysisModelCatalog.recommendedProcessing(for: reasoningService)
        return analysisModel == model.id && analysisThinking == model.recommendedThinking && analysisProcessing == expectedProcessing
    }
    var isOpenAIAnalysis: Bool { reasoningService == .sharedOpenAI || reasoningService == .separateOpenAI }
    var supportsOpenAIFast: Bool {
        isOpenAIAnalysis && (AnalysisModelCatalog.model(analysisModel, service: reasoningService)?.supportsFastProcessing ?? false)
    }
    var usesOpenAIFast: Bool { analysisProcessing == .fast }
    /// Explicit provider selection in the model chooser applies its recommendation.
    /// Loading saved settings or switching credential sharing does not reset it.
    mutating func selectRecommendedAnalysisService(_ service: ReasoningService) {
        selectAnalysisService(service)
        applyAnalysisRecommendation()
    }
    mutating func applyAnalysisRecommendation() {
        guard let model = AnalysisModelCatalog.recommended(for: reasoningService) else { return }
        selectAnalysisModel(model.id)
        analysisThinking = model.recommendedThinking
        if isOpenAIAnalysis { openAIProcessing = AnalysisModelCatalog.recommendedProcessing(for: reasoningService) }
    }
    /// Only recognized standard routes receive public metrics/prices. A custom
    /// proxy or a Coding Plan endpoint must not inherit another route's figures.
    var analysisStandardRoute: String? {
        switch reasoningService {
        case .sharedOpenAI, .separateOpenAI: return "openai"
        case .anthropic: return "anthropic"
        case .deepSeek: return "deepseek"
        case .compatible: return nil
        case .qwen, .glm, .kimi:
            guard let endpoint = try? presetConnection?.endpoint(), endpoint.port == nil else { return nil }
            let value = endpoint.absoluteString
            let routes = [
                "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions": "qwen-cn",
                "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions": "qwen-intl",
                "https://open.bigmodel.cn/api/paas/v4/chat/completions": "glm-cn",
                "https://api.z.ai/api/paas/v4/chat/completions": "glm-intl",
                "https://api.moonshot.cn/v1/chat/completions": "kimi-cn",
                "https://api.moonshot.ai/v1/chat/completions": "kimi-intl"
            ]
            guard let route = routes[value], route.hasPrefix(reasoningService.rawValue + "-") else { return nil }
            return route
        }
    }
}
