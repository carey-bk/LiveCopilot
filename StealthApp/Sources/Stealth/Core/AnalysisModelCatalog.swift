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
    case effortOnly
    case none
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
              migrationTargetModelID: "kimi-k3.1-pro-highspeed"),

        // Google Gemini (OpenAI-compatible endpoint: reasoning_effort only; thinking cannot be disabled on 3/4)
        .init(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", service: .gemini,
              modes: [.low, .medium, .high], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .effortOnly,
              thinkingAliases: [.disabled: .low, .enabled: .medium, .xhigh: .high, .max: .high]),
        .init(id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", service: .gemini,
              modes: [.low, .medium, .high, .xhigh], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .effortOnly,
              thinkingAliases: [.disabled: .low, .enabled: .medium, .max: .xhigh]),
        .init(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash-Lite", service: .gemini,
              modes: [.low, .medium, .high], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .effortOnly,
              thinkingAliases: [.disabled: .low, .enabled: .medium, .xhigh: .high, .max: .high]),
        .init(id: "gemini-3.1-flash-lite", name: "Gemini 3.1 Flash-Lite", service: .gemini,
              modes: [.low, .medium, .high], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .effortOnly,
              thinkingAliases: [.disabled: .low, .enabled: .medium, .xhigh: .high, .max: .high]),
        .init(id: "gemini-4-neon", name: "Gemini 4 Neon", service: .gemini,
              modes: [.low, .medium, .high, .xhigh], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .effortOnly,
              thinkingAliases: [.disabled: .low, .enabled: .medium, .max: .xhigh]),

        // Volcengine Doubao (direct model IDs require activation in Ark Console -> 开通管理, or use ep-xxxxxxxx)
        .init(id: "doubao-seed-2-1-turbo-260628", name: "Doubao Seed 2.1 Turbo", service: .volcengine,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "doubao-seed-2-1-lite-260915", name: "Doubao Seed 2.1 Lite", service: .volcengine,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "doubao-seed-2-1-pro-260915", name: "Doubao Seed 2.1 Pro", service: .volcengine,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "doubao-seed-evolving", name: "Doubao Seed Evolving", service: .volcengine,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),

        // OpenRouter (aggregated multi-provider routing; omit vendor-specific thinking fields)
        .init(id: "google/gemini-3.1-flash-lite", name: "Gemini 3.1 Flash-Lite", service: .openRouter,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "openai/gpt-6-sol", name: "GPT-6 Sol", service: .openRouter,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5", service: .openRouter,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "deepseek/deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash", service: .openRouter,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),

        // Groq (LPU ultra-low-latency inference)
        .init(id: "openai/gpt-oss-120b", name: "GPT-OSS 120B", service: .groq,
              modes: [.low, .medium, .high], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .effortOnly,
              thinkingAliases: [.disabled: .low, .enabled: .medium, .xhigh: .high, .max: .high]),
        .init(id: "qwen/qwen3.8-27b", name: "Qwen 3.8 27B", service: .groq,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "llama-3.3-70b-versatile", name: "Llama 3.3 70B", service: .groq,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "openai/gpt-oss-20b", name: "GPT-OSS 20B", service: .groq,
              modes: [.low, .medium, .high], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .effortOnly,
              thinkingAliases: [.disabled: .low, .enabled: .medium, .xhigh: .high, .max: .high]),

        // Cerebras (Wafer-Scale Engine ultra-fast inference)
        .init(id: "gpt-oss-120b", name: "GPT-OSS 120B", service: .cerebras,
              modes: [.low, .medium, .high], recommendedThinking: .low,
              processingModes: [.standard], wireStyle: .effortOnly,
              thinkingAliases: [.disabled: .low, .enabled: .medium, .xhigh: .high, .max: .high]),
        .init(id: "qwen-3.8-27b", name: "Qwen 3.8 27B", service: .cerebras,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "llama-3.3-70b", name: "Llama 3.3 70B", service: .cerebras,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),

        // SiliconFlow (China high-speed open-source domestic model cloud)
        .init(id: "deepseek-ai/DeepSeek-V4.1-Flash", name: "DeepSeek V4.1 Flash", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "zai-org/GLM-5.3-Flash", name: "GLM-5.3 Flash", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "Qwen/Qwen3.8-27B", name: "Qwen3.8 27B", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "Qwen/Qwen3.6-35B-A3B", name: "Qwen3.6 35B-A3B", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "Qwen/Qwen3.5-397B-A17B", name: "Qwen3.5 397B-A17B", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "Qwen/Qwen3.5-122B-A10B", name: "Qwen3.5 122B-A10B", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "MiniMaxAI/MiniMax-H3", name: "MiniMax-H3", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "tencent/Hy4-preview", name: "Hunyuan Hy4 Preview", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "meituan-longcat/LongCat-2.0", name: "LongCat 2.0", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "deepseek-ai/DeepSeek-V3.2", name: "DeepSeek V3.2", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "zai-org/GLM-5.3", name: "GLM-5.3", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "deepseek-ai/DeepSeek-V4-Pro", name: "DeepSeek V4 Pro", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "Pro/moonshotai/Kimi-K2.6", name: "Kimi K2.6 (Pro)", service: .siliconFlow,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),

        // Ollama (local inference; dynamic models discovered from /v1/models or /api/tags)
        .init(id: "qwen3:8b", name: "qwen3:8b", service: .ollama,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "llama3.2:latest", name: "llama3.2:latest", service: .ollama,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:]),
        .init(id: "deepseek-r1:8b", name: "deepseek-r1:8b", service: .ollama,
              modes: [.modelDefault], recommendedThinking: .modelDefault,
              processingModes: [.standard], wireStyle: .none, thinkingAliases: [:])
    ]
    static func models(for service: ReasoningService) -> [AnalysisModel] {
        models.filter { $0.service == (service == .sharedOpenAI ? .separateOpenAI : service) }
    }
    static func model(_ id: String, service: ReasoningService) -> AnalysisModel? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return models(for: service).first { $0.id.lowercased() == key }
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
        case .gemini: text = ("Low-latency Flash / Hydrogen models with 1M context, well-suited for live meeting Q&A.", "主打低延迟 Flash / Hydrogen 系列与百万级长上下文，适合实时会议问答。")
        case .deepSeek: text = ("Fast, cost-conscious answers for conversations primarily in Chinese.", "擅长中文对话，输出速度快，适合以中文为主的面试和会议。")
        case .qwen: text = ("Balanced speed, Chinese-language ability and cost for everyday exchanges.", "适合中英文问答与日常交流，兼顾响应速度、中文能力和成本。")
        case .glm: text = ("Faster output than Flash, at a higher price, for longer live answers.", "比普通 Flash 输出更快、价格更高，适合实时生成较长回答。")
        case .kimi: text = ("For complex questions with adaptive highspeed output.", "适合复杂理解与深度回答，默认采用高速输出通道。")
        case .volcengine: text = ("Doubao & Ark hosted models with low Chinese latency; supports custom ep-xxxxxxxx endpoints.", "火山方舟豆包与托管模型，中文低延迟响应；支持自定义接入点 ID（ep-xxxxxxxx）。")
        case .openRouter: text = ("Unified multi-provider gateway for fast and flagship models; fetch /models or enter any ID.", "多厂商统一聚合网关，支持一键拉取 /models 或手动输入任意模型 ID。")
        case .groq: text = ("LPU-accelerated open-weight models with ultra-low TTFT and blazing token speed.", "LPU 极速推理开源模型，主打超低首字延迟与极速流式输出。")
        case .cerebras: text = ("Wafer-scale CS-3 inference delivering 1,800–3,000 tok/s for instant live replies.", "晶圆级芯片极速推理（千级 tok/s），适合对响应速度要求极高的实时场景。")
        case .siliconFlow: text = ("High-speed domestic cloud for Qwen and DeepSeek models at cost-effective rates.", "国内高性价比开源模型高速推理云，预置常用 Qwen 与 DeepSeek 快速模型。")
        case .ollama: text = ("Private local models running on your Mac or LAN — no API key required.", "运行在本机或局域网的私有本地模型，无需 API Key，速度取决于本地硬件。")
        case .compatible: text = ("Use the model ID and endpoint supplied by your service.", "使用服务商提供的模型 ID 与接口地址。")
        }
        return ServiceGuide.text(text.0, text.1, language)
    }
    static func tags(for service: ReasoningService, language: AppLanguage) -> String {
        let text: (String, String)
        switch service {
        case .sharedOpenAI, .separateOpenAI: text = ("Technical quality · Fast response", "技术质量 · 快速响应")
        case .anthropic: text = ("High answer quality · Adaptive thinking", "高回答质量 · 自适应思考")
        case .gemini: text = ("Low latency · 1M context", "低延迟 · 百万上下文")
        case .deepSeek: text = ("Chinese-friendly · Low cost", "中文友好 · 低成本")
        case .qwen: text = ("Chinese-friendly · Balanced", "中文友好 · 稳定均衡")
        case .glm: text = ("Fast output · Live conversations", "高速输出 · 实时优先")
        case .kimi: text = ("Complex questions · Highspeed", "复杂问答 · 高速输出")
        case .volcengine: text = ("Chinese low-latency · Ark endpoints", "中文低延迟 · 支持接入点")
        case .openRouter: text = ("Multi-provider · Model discovery", "多厂商聚合 · 模型发现")
        case .groq: text = ("LPU ultra-fast · Low TTFT", "LPU 极速 · 超低首答")
        case .cerebras: text = ("Wafer-scale · Ultra-high tok/s", "晶圆级极速 · 千级吐字")
        case .siliconFlow: text = ("Domestic cloud · Cost-effective", "国内高速云 · 高性价比")
        case .ollama: text = ("Local private · No API key", "本地隐私 · 免密钥")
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
            case _ where reasoningService.isPreset: return reasoningService.normalizedThinking(presetConnection!.thinking, model: analysisModel)
            case .compatible: return .modelDefault
            default: return .modelDefault
            }
        }
        set {
            let mode = AnalysisModelCatalog.normalized(newValue, model: analysisModel, service: reasoningService)
            switch reasoningService {
            case .sharedOpenAI, .separateOpenAI: reasoningEffort = mode == .modelDefault ? "" : mode.referenceKey
            case .anthropic: anthropicEffort = mode == .modelDefault ? "" : mode.referenceKey
            case .deepSeek: deepSeekEffort = mode == .modelDefault ? "" : mode.referenceKey
            case _ where reasoningService.isPreset: presetConnection?.thinking = mode
            case .compatible: break
            default: break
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
        case .ollama: return "ollama-local"
        case .compatible: return nil
        case _ where reasoningService.isPreset:
            guard let endpoint = try? presetConnection?.endpoint(allowInsecureLocal: reasoningService.allowsLocalHTTP), endpoint.port == nil else { return nil }
            let value = endpoint.absoluteString
            let routes: [String: (ReasoningService, String)] = [
                "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions": (.qwen, "qwen-cn"),
                "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions": (.qwen, "qwen-intl"),
                "https://open.bigmodel.cn/api/paas/v4/chat/completions": (.glm, "glm-cn"),
                "https://api.z.ai/api/paas/v4/chat/completions": (.glm, "glm-intl"),
                "https://api.moonshot.cn/v1/chat/completions": (.kimi, "kimi-cn"),
                "https://api.moonshot.ai/v1/chat/completions": (.kimi, "kimi-intl"),
                "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions": (.gemini, "gemini"),
                "https://openrouter.ai/api/v1/chat/completions": (.openRouter, "openrouter"),
                "https://api.groq.com/openai/v1/chat/completions": (.groq, "groq"),
                "https://api.cerebras.ai/v1/chat/completions": (.cerebras, "cerebras"),
                "https://ark.cn-beijing.volces.com/api/v3/chat/completions": (.volcengine, "volcengine"),
                "https://api.siliconflow.cn/v1/chat/completions": (.siliconFlow, "siliconflow")
            ]
            guard let (expectedService, route) = routes[value], expectedService == reasoningService else { return nil }
            return route
        default:
            return nil
        }
    }
}
