import Foundation

/// Product display thresholds supplied by the owner, not benchmark grades.
/// Classify the actual displayed values; never infer a tier from a model name.
enum AnalysisMetricTier: Hashable {
    case fast, steady, slow, inexpensive, moderatePrice, expensive, uncertain

    static func latency(_ seconds: Double?) -> Self? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        return seconds <= 1.5 ? .fast : seconds <= 3.5 ? .steady : .slow
    }
    static func generation(_ tokens: Double?) -> Self? {
        guard let tokens, tokens.isFinite, tokens > 0 else { return nil }
        return tokens >= 100 ? .fast : tokens >= 50 ? .steady : .slow
    }
    static func price(_ output: Double?, currency: AnalysisCurrency) -> Self? {
        guard let output, output.isFinite, output >= 0 else { return nil }
        // Rated in the provider's own quote currency: ≤¥10 / ≤$1.5 inexpensive, ≤¥70 / ≤$10 moderate.
        let low = currency == .cny ? 10.0 : 1.5
        let high = currency == .cny ? 70.0 : 10.0
        return output <= low ? .inexpensive : output <= high ? .moderatePrice : .expensive
    }
    static func bounds(_ text: String) -> ClosedRange<Double>? {
        let pieces = text.components(separatedBy: "–")
        guard (1...2).contains(pieces.count), let lower = Double(pieces[0]),
              let upper = Double(pieces.last!), lower.isFinite, upper.isFinite,
              lower >= 0, upper >= lower else { return nil }
        return lower...upper
    }
    static func range(_ text: String, classify: (Double?) -> Self?) -> Self? {
        guard let bounds = bounds(text), let first = classify(bounds.lowerBound),
              let last = classify(bounds.upperBound) else { return nil }
        return first == last ? first : .uncertain
    }
}

/// Distinguishes historical October snapshots, AA Performance v3 (Nov 2026+),
/// third-party gateway references, community expectations and local benchmarks.
enum AnalysisPerformanceSourceKind: Equatable {
    case octoberSnapshot
    case aaV3Snapshot
    case thirdPartyGateway
    case communityReference
    case localBenchmark

    func label(_ language: AppLanguage) -> String {
        switch self {
        case .octoberSnapshot: return ServiceGuide.text("Public snapshot (Oct 2026 methodology)", "公开快照（2026 年 10 月口径）", language)
        case .aaV3Snapshot: return ServiceGuide.text("Public snapshot (AA Performance v3)", "公开快照（AA Performance v3）", language)
        case .thirdPartyGateway: return ServiceGuide.text("Third-party gateway public reference", "第三方网关公开参考", language)
        case .communityReference: return ServiceGuide.text("Community / vendor reference", "社区／厂商参考", language)
        case .localBenchmark: return ServiceGuide.text("Local benchmark", "本机实测", language)
        }
    }
}

/// Curated public snapshots, never fetched while selecting a model.
/// TTFT may include reasoning tokens; TTFA is when an answer becomes visible.
/// Matched strictly by (service, model, route, effort, processing).
struct AnalysisPerformanceSample: Equatable {
    let service: ReasoningService
    let model: String
    let route: String
    let effort: String
    let processing: AnalysisProcessing
    let firstTokenSeconds: Double
    let tokensPerSecond: Double
    let firstAnswerSeconds: Double?
    let source: String
    let url: String
    let capturedAt: String
    let method: String
    var sourceKind: AnalysisPerformanceSourceKind = .octoberSnapshot
    var productReference: Bool { sourceKind == .communityReference }
}

struct AnalysisPerformanceSelection {
    let effort: String
    let sample: AnalysisPerformanceSample?
    let matchesConfiguration: Bool

    /// Only same-service, same-model, same-route, same-effort, same-processing
    /// verified public measurements can populate the card.
    var matchingSample: AnalysisPerformanceSample? { matchesConfiguration ? sample : nil }
}

enum AnalysisPerformance {
    /// November 2026 AA Performance v3 direct-route public snapshots.
    /// Never presented as local LiveCopilot measurements.
    private static let november2026Snapshots: [AnalysisPerformanceSample] = [
        .init(service: .separateOpenAI, model: "gpt-6.2-sol", route: "openai", effort: "low", processing: .standard,
              firstTokenSeconds: 2.18, tokensPerSecond: 53, firstAnswerSeconds: 2.18,
              source: "Artificial Analysis (v3)", url: "https://artificialanalysis.ai/models/gpt-6-2-sol",
              capturedAt: "2026-11-28", method: "AA Performance v3 public snapshot (OpenAI direct, 5-day rolling)",
              sourceKind: .aaV3Snapshot),
        .init(service: .separateOpenAI, model: "gpt-6.2-sol", route: "openai", effort: "medium", processing: .standard,
              firstTokenSeconds: 3.90, tokensPerSecond: 56, firstAnswerSeconds: 3.90,
              source: "Artificial Analysis (v3)", url: "https://artificialanalysis.ai/models/gpt-6-2-sol",
              capturedAt: "2026-11-28", method: "AA Performance v3 public snapshot (OpenAI direct, 5-day rolling)",
              sourceKind: .aaV3Snapshot),
        .init(service: .separateOpenAI, model: "gpt-6.1-terra", route: "openai", effort: "none", processing: .standard,
              firstTokenSeconds: 2.53, tokensPerSecond: 57, firstAnswerSeconds: 2.53,
              source: "Artificial Analysis (v3)", url: "https://artificialanalysis.ai/models/gpt-6-1-terra",
              capturedAt: "2026-11-28", method: "AA Performance v3 public snapshot (OpenAI direct, 5-day rolling)",
              sourceKind: .aaV3Snapshot),
        .init(service: .separateOpenAI, model: "gpt-6.1-terra", route: "openai", effort: "low", processing: .standard,
              firstTokenSeconds: 3.08, tokensPerSecond: 56, firstAnswerSeconds: 3.08,
              source: "Artificial Analysis (v3)", url: "https://artificialanalysis.ai/models/gpt-6-1-terra",
              capturedAt: "2026-11-28", method: "AA Performance v3 public snapshot (OpenAI direct, 5-day rolling)",
              sourceKind: .aaV3Snapshot),
        .init(service: .anthropic, model: "claude-sonnet-5-5", route: "anthropic", effort: "low", processing: .standard,
              firstTokenSeconds: 3.55, tokensPerSecond: 136, firstAnswerSeconds: 3.55,
              source: "Artificial Analysis (v3)", url: "https://artificialanalysis.ai/models/claude-sonnet-5-5",
              capturedAt: "2026-11-28", method: "AA Performance v3 public snapshot (Anthropic direct, 5-day rolling)",
              sourceKind: .aaV3Snapshot),
        .init(service: .anthropic, model: "claude-sonnet-5-5", route: "anthropic", effort: "medium", processing: .standard,
              firstTokenSeconds: 5.32, tokensPerSecond: 140, firstAnswerSeconds: 5.32,
              source: "Artificial Analysis (v3)", url: "https://artificialanalysis.ai/models/claude-sonnet-5-5",
              capturedAt: "2026-11-28", method: "AA Performance v3 public snapshot (Anthropic direct, 5-day rolling)",
              sourceKind: .aaV3Snapshot),
        .init(service: .anthropic, model: "claude-haiku-5-5", route: "anthropic", effort: "low", processing: .standard,
              firstTokenSeconds: 7.05, tokensPerSecond: 219, firstAnswerSeconds: 7.05,
              source: "Artificial Analysis (v3)", url: "https://artificialanalysis.ai/models/claude-haiku-5-5",
              capturedAt: "2026-11-28", method: "AA Performance v3 public snapshot (Anthropic direct, 5-day rolling)",
              sourceKind: .aaV3Snapshot),
        .init(service: .anthropic, model: "claude-opus-5-5", route: "anthropic", effort: "medium", processing: .standard,
              firstTokenSeconds: 13.79, tokensPerSecond: 107, firstAnswerSeconds: 13.79,
              source: "Artificial Analysis (v3)", url: "https://artificialanalysis.ai/models/claude-opus-5-5",
              capturedAt: "2026-11-28", method: "AA Performance v3 public snapshot (Anthropic direct, 5-day rolling)",
              sourceKind: .aaV3Snapshot),
        .init(service: .qwen, model: "qwen4-max", route: "qwen-cn", effort: "none", processing: .standard,
              firstTokenSeconds: 1.78, tokensPerSecond: 69, firstAnswerSeconds: 1.78,
              source: "OpenRouter", url: "https://openrouter.ai/qwen/qwen4-max",
              capturedAt: "2026-11-28", method: "OpenRouter public p50 measurement (non-thinking reference)",
              sourceKind: .thirdPartyGateway),
        .init(service: .qwen, model: "qwen4-max", route: "qwen-intl", effort: "none", processing: .standard,
              firstTokenSeconds: 1.78, tokensPerSecond: 69, firstAnswerSeconds: 1.78,
              source: "OpenRouter", url: "https://openrouter.ai/qwen/qwen4-max",
              capturedAt: "2026-11-28", method: "OpenRouter public p50 measurement (non-thinking reference)",
              sourceKind: .thirdPartyGateway)
    ]

    static let samples: [AnalysisPerformanceSample] = {
        let legacy: [AnalysisPerformanceSample] = AnalysisConfigurations.all.compactMap { row in
            guard row.kind != .estimate, let ttft = row.firstTokenSeconds, let speed = row.tokensPerSecond,
                  let route = AnalysisConfigurations.route(for: row.service) else { return nil }
            let firstAnswer: Double? = row.model == "kimi-k2.6" && row.thinking == .enabled ? 80.95 :
                ["deepseek-flash", "kimi-k2.6"].contains(row.model) && row.thinking == .disabled ? ttft : nil
            let kind: AnalysisPerformanceSourceKind = row.kind == .community ? .communityReference :
                row.source.lowercased().contains("openrouter") ? .thirdPartyGateway : .octoberSnapshot
            return .init(service: row.service, model: row.model, route: route, effort: row.thinking.referenceKey,
                         processing: row.processing, firstTokenSeconds: ttft, tokensPerSecond: speed,
                         firstAnswerSeconds: firstAnswer, source: row.source, url: row.sourceURL,
                         capturedAt: row.date, method: row.basis, sourceKind: kind)
        }
        return legacy + november2026Snapshots
    }()

    static func selection(_ settings: AppSettings) -> AnalysisPerformanceSelection {
        let effort = settings.analysisThinking.referenceKey
        let normalizedService: ReasoningService = settings.reasoningService == .sharedOpenAI ? .separateOpenAI : settings.reasoningService
        guard let route = settings.analysisStandardRoute,
              let model = AnalysisModelCatalog.model(settings.analysisModel, service: settings.reasoningService) else {
            return .init(effort: effort, sample: nil, matchesConfiguration: false)
        }
        let sample = samples.first {
            $0.service == normalizedService &&
            $0.model == model.id &&
            $0.route == route &&
            $0.effort == effort &&
            $0.processing == settings.analysisProcessing
        }
        return .init(effort: effort, sample: sample, matchesConfiguration: sample != nil)
    }

    /// Derived conservative estimate range for OpenAI Fast/Ultrafast when a model has a
    /// verified Standard snapshot (e.g. gpt-6.2-sol, gpt-6.1-terra) but no separate Fast row.
    struct ProcessingEstimate: Equatable {
        let ttft: String
        let speed: String
        let source: String
        let sourceURL: String
        let date: String
        let basisEN: String
        let basisZH: String
    }

    static func estimatedRange(_ settings: AppSettings) -> ProcessingEstimate? {
        if settings.isOpenAIAnalysis, settings.analysisProcessing != .standard {
            var standardSettings = settings
            standardSettings.openAIProcessing = .standard
            guard let base = selection(standardSettings).matchingSample else { return nil }
            let isUltrafast = settings.analysisProcessing == .ultrafast
            let ttftLo = (base.firstTokenSeconds * (isUltrafast ? 0.30 : 0.55) * 10).rounded() / 10
            let ttftHi = (base.firstTokenSeconds * (isUltrafast ? 0.65 : 0.90) * 10).rounded() / 10
            let speedLo = Int((base.tokensPerSecond * (isUltrafast ? 2.0 : 1.3)).rounded())
            let speedHi = Int((base.tokensPerSecond * (isUltrafast ? 3.5 : 2.0)).rounded())
            let ttft = String(format: "%.1f–%.1f", locale: Locale(identifier: "en_US_POSIX"), ttftLo, ttftHi)
            let speed = "\(speedLo)–\(speedHi)"
            return ProcessingEstimate(
                ttft: ttft,
                speed: speed,
                source: "OpenAI",
                sourceURL: isUltrafast
                    ? "https://developers.openai.com/api/docs/guides/ultrafast-mode"
                    : "https://developers.openai.com/api/docs/guides/priority-processing",
                date: base.capturedAt,
                basisEN: isUltrafast
                    ? "Estimated conservatively from the Standard public snapshot for Ultrafast tier; not a separate measurement."
                    : "Estimated conservatively from the Standard public snapshot for Fast tier (up to ~2x throughput); not a separate measurement.",
                basisZH: isUltrafast
                    ? "无当前档位独立测速；基于对应 Standard 公开快照按 Ultrafast 档位保守估算，非实测。"
                    : "无当前档位独立测速；基于对应 Standard 公开快照按 Fast 档位（最高约 2x 吞吐）保守估算，非实测。"
            )
        }
        guard settings.analysisStandardRoute != nil else { return nil }
        let modelKey = settings.analysisModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch settings.reasoningService {
        case .gemini:
            let map: [String: (String, String)] = [
                "gemini-3.8-flash": ("0.6–1.4", "110–180"),
                "gemini-4-hydrogen": ("0.6–1.4", "110–180"),
                "gemini-3.5-flash-lite": ("0.4–0.9", "150–260"),
                "gemini-3.1-flash-lite": ("0.4–0.9", "150–260"),
                "gemini-4-neon": ("1.0–2.2", "85–140")
            ]
            guard let pair = map[modelKey] else { return nil }
            return .init(ttft: pair.0, speed: pair.1, source: "Google Gemini",
                         sourceURL: "https://ai.google.dev/gemini-api/docs/models", date: "2026-11-29",
                         basisEN: "Estimated range for Gemini OpenAI-compatible API (Low thinking); not a local measurement.",
                         basisZH: "基于 Google Gemini OpenAI 兼容接口（Low 档位）的参考估算区间，非本机实测。")
        case .openRouter:
            let map: [String: (String, String)] = [
                "google/gemini-3.1-flash-lite": ("0.5–1.2", "120–220"),
                "openai/gpt-6-sol": ("0.9–1.8", "85–120"),
                "anthropic/claude-sonnet-5.5": ("1.5–3.5", "95–140"),
                "deepseek/deepseek-v4.1-flash": ("1.0–1.8", "140–220")
            ]
            guard let pair = map[modelKey] else { return nil }
            return .init(ttft: pair.0, speed: pair.1, source: "OpenRouter",
                         sourceURL: "https://openrouter.ai/models", date: "2026-11-29",
                         basisEN: "Estimated range across OpenRouter routed providers; actual speed varies by upstream host.",
                         basisZH: "OpenRouter 多节点路由估算区间；实际延迟与速度取决于上游托管节点。")
        case .groq:
            let map: [String: (String, String)] = [
                "openai/gpt-oss-120b": ("0.3–0.8", "350–600"),
                "openai/gpt-oss-20b": ("0.2–0.5", "550–1000"),
                "qwen/qwen3.8-27b": ("0.3–0.7", "300–550"),
                "llama-3.3-70b-versatile": ("0.3–0.6", "250–350")
            ]
            guard let pair = map[modelKey] else { return nil }
            return .init(ttft: pair.0, speed: pair.1, source: "Groq LPU",
                         sourceURL: "https://console.groq.com/docs/models", date: "2026-11-29",
                         basisEN: "Estimated range for Groq LPU inference; not a local measurement.",
                         basisZH: "基于 Groq LPU 推理架构的参考估算区间，非本机实测。")
        case .cerebras:
            let map: [String: (String, String)] = [
                "gpt-oss-120b": ("0.2–0.5", "1800–3000"),
                "qwen-3.8-27b": ("0.2–0.5", "1200–1850"),
                "llama-3.3-70b": ("0.2–0.5", "1500–2200")
            ]
            guard let pair = map[modelKey] else { return nil }
            return .init(ttft: pair.0, speed: pair.1, source: "Cerebras CS-3",
                         sourceURL: "https://inference-docs.cerebras.ai/models/overview", date: "2026-11-29",
                         basisEN: "Estimated range based on Cerebras published CS-3 throughput; not a local measurement.",
                         basisZH: "基于 Cerebras 官方 CS-3 吞吐标称的参考估算区间，非本机实测。")
        case .volcengine:
            let map: [String: (String, String)] = [
                "doubao-seed-2-1-lite-260915": ("0.5–1.2", "100–160"),
                "doubao-seed-2-1-pro-260915": ("1.0–2.5", "65–110"),
                "doubao-seed-2-1-turbo-260628": ("0.5–1.2", "110–170"),
                "doubao-seed-evolving": ("0.6–1.5", "90–150")
            ]
            guard let pair = map[modelKey] else { return nil }
            return .init(ttft: pair.0, speed: pair.1, source: "Volcengine Ark",
                         sourceURL: "https://www.volcengine.com/docs/82379/1330626", date: "2026-11-29",
                         basisEN: "Estimated range for Volcengine Ark Beijing region; custom ep-xxxxxxxx endpoints vary by model.",
                         basisZH: "火山方舟（北京地域）参考估算区间；自定义接入点（ep-xxxxxxxx）速度取决于绑定模型。")
        case .kimi:
            guard modelKey == "kimi-k3.1-pro-highspeed", settings.analysisThinking == .low else { return nil }
            return .init(ttft: "0.8–1.8", speed: "65–115", source: "Moonshot AI",
                         sourceURL: "https://platform.kimi.com/docs/guide/kimi-k3-1-pro-quickstart", date: "2026-11-29",
                         basisEN: "Estimated range from Moonshot's 2–3x Highspeed spec over first-party K3.1 Pro; not a local measurement.",
                         basisZH: "基于 Moonshot 官方 Highspeed（标准版 2–3x 速度）说明推算的参考区间，非本机实测。")
        case .siliconFlow:
            let map: [String: (String, String)] = [
                "deepseek-ai/deepseek-v4.1-flash": ("0.8–1.8", "80–150"),
                "zai-org/glm-5.3-flash": ("0.8–2.0", "70–130"),
                "qwen/qwen3.8-27b": ("0.6–1.5", "70–130"),
                "qwen/qwen3.6-35b-a3b": ("0.5–1.3", "85–160"),
                "tencent/hy4-preview": ("0.8–2.0", "65–120"),
                "meituan-longcat/longcat-2.0": ("0.7–1.6", "75–140"),
                "deepseek-ai/deepseek-v3.2": ("1.0–2.2", "50–100"),
                "zai-org/glm-5.3": ("1.5–3.5", "45–85"),
                "deepseek-ai/deepseek-v4-pro": ("1.5–4.0", "40–80"),
                "pro/moonshotai/kimi-k2.6": ("1.2–2.8", "50–90")
            ]
            guard let pair = map[modelKey] else { return nil }
            return .init(ttft: pair.0, speed: pair.1, source: "SiliconFlow",
                         sourceURL: "https://cloud.siliconflow.cn/models", date: "2026-11-29",
                         basisEN: "Estimated range for SiliconFlow China cloud endpoints; not a local measurement.",
                         basisZH: "硅基流动国内节点参考估算区间，非本机实测。")
        default:
            return nil
        }
    }

    /// True when the chosen model or reasoning tier is too slow for real-time Q&A
    /// (heavy models or submenu reasoning tiers). UI replaces latency/speed metrics with a warning.
    static func isDiscouragedForRealTime(_ settings: AppSettings) -> Bool {
        guard settings.reasoningService != .compatible,
              let model = AnalysisModelCatalog.model(settings.analysisModel, service: settings.reasoningService) else { return false }
        if model.notSuitableForRealTime { return true }
        guard settings.analysisThinking != .modelDefault else { return false }
        return !AnalysisConfigurations.recommended(model: model.id, thinking: settings.analysisThinking, processing: .standard) &&
               !AnalysisConfigurations.recommended(model: model.id, thinking: settings.analysisThinking, processing: settings.analysisProcessing)
    }
}
