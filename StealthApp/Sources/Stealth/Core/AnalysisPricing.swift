import Foundation

enum AnalysisCurrency: String { case cny = "CNY", usd = "USD"
    var symbol: String { self == .cny ? "¥" : "$" }
}

struct AnalysisExchangeRate: Equatable {
    let cnyPerUSD: Double
    let date: String
    let sourceURL: String
    // ECB 2026-10-09: 1 EUR = 1.1206 USD = 7.4992 CNY.
    static let snapshot = Self(cnyPerUSD: 7.4992 / 1.1206, date: "2026-10-09",
                              sourceURL: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")
    func convert(_ value: Double, from: AnalysisCurrency, to: AnalysisCurrency) -> Double {
        from == to ? value : to == .cny ? value * cnyPerUSD : value / cnyPerUSD
    }
}

struct AnalysisPrice: Equatable {
    let model: String
    let route: String
    let processing: AnalysisProcessing
    let currency: AnalysisCurrency
    let input: Double
    let output: Double
    let peakInput: Double?
    let peakOutput: Double?
    let sourceURL: String
    let checkedAt: String
    let conditionsEN: String
    let conditionsZH: String
    let unit = 1_000_000
    var hasPeakRates: Bool { peakInput != nil && peakOutput != nil }
    func conditions(_ language: AppLanguage) -> String { ServiceGuide.text(conditionsEN, conditionsZH, language) }
}

struct AnalysisPriceDisplay {
    let quote: AnalysisPrice
    let currency: AnalysisCurrency
    var exchangeRate: AnalysisExchangeRate? { quote.currency == currency ? nil : .snapshot }
    var input: Double { AnalysisExchangeRate.snapshot.convert(quote.input, from: quote.currency, to: currency) }
    var output: Double { AnalysisExchangeRate.snapshot.convert(quote.output, from: quote.currency, to: currency) }
    var peakInput: Double? { quote.peakInput.map { AnalysisExchangeRate.snapshot.convert($0, from: quote.currency, to: currency) } }
    var peakOutput: Double? { quote.peakOutput.map { AnalysisExchangeRate.snapshot.convert($0, from: quote.currency, to: currency) } }
    var hasPeakRates: Bool { quote.hasPeakRates }
    func amount(_ value: Double) -> String { currency.symbol + String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value) }
    func summary(_ language: AppLanguage) -> String {
        if let peakIn = peakInput, let peakOut = peakOutput {
            return ServiceGuide.text(
                "Input \(amount(input)) / Output \(amount(output)) (off-peak) · Peak \(amount(peakIn)) / \(amount(peakOut))",
                "输入 \(amount(input)) / 输出 \(amount(output))（低峰）· 高峰 \(amount(peakIn)) / \(amount(peakOut))",
                language)
        }
        return ServiceGuide.text("Input \(amount(input)) / Output \(amount(output))", "输入 \(amount(input)) / 输出 \(amount(output))", language)
    }
    func peakNote(_ language: AppLanguage) -> String? {
        guard let peakIn = peakInput, let peakOut = peakOutput else { return nil }
        return ServiceGuide.text(
            "Off-peak shown above; peak rate: Input \(amount(peakIn)) / Output \(amount(peakOut))",
            "上方为低峰价；高峰价：输入 \(amount(peakIn)) / 输出 \(amount(peakOut))",
            language)
    }
}

/// Standard uncached text input/output per million tokens, decoupled from performance snapshots.
/// Language chooses presentation currency, never a different API region. Unknown
/// routes deliberately have no quote. Updates require a new reviewed snapshot.
enum AnalysisPricing {
    private static func quote(_ model: String, _ route: String, _ currency: AnalysisCurrency, _ input: Double, _ output: Double,
                              processing: AnalysisProcessing = .standard,
                              peakInput: Double? = nil, peakOutput: Double? = nil,
                              checkedAt: String = "2026-11-28",
                              _ url: String, _ en: String, _ zh: String) -> AnalysisPrice {
        .init(model: model, route: route, processing: processing, currency: currency,
              input: input, output: output, peakInput: peakInput, peakOutput: peakOutput,
              sourceURL: url, checkedAt: checkedAt, conditionsEN: en, conditionsZH: zh)
    }
    static let quotes: [AnalysisPrice] = [
        // OpenAI Standard & Fast (≤272K short context, verified 2026-11-28)
        quote("gpt-6-luna", "openai", .usd, 0.10, 0.50,
              "https://developers.openai.com/api/docs/models/gpt-6-luna",
              "Standard API, ≤272K input tokens. Cache, longer contexts, regional processing and Fast/Flex/Batch have separate rates.",
              "标准 API，输入不超过 272K Token；缓存、更长上下文、区域处理及 Fast/Flex/Batch 另有报价。"),
        quote("gpt-6-luna", "openai", .usd, 0.20, 1.00, processing: .fast,
              "https://developers.openai.com/api/docs/guides/fast-mode",
              "Fast processing tier, ≤272K input tokens. 2× Standard rate; cache and longer contexts billed separately.",
              "Fast 处理档位，输入不超过 272K Token；为标准档 2 倍费率，缓存与更长上下文另计。"),
        quote("gpt-6-sol", "openai", .usd, 2, 10,
              "https://developers.openai.com/api/docs/models/gpt-6-sol",
              "Standard API, ≤272K input tokens. Cache, longer contexts and other processing tiers have separate rates.",
              "标准 API，输入不超过 272K Token；缓存、更长上下文及其他处理档位另有报价。"),
        quote("gpt-6-sol", "openai", .usd, 4, 20, processing: .fast,
              "https://developers.openai.com/api/docs/guides/fast-mode",
              "Fast processing tier, ≤272K input tokens. 2× Standard rate; cache and longer contexts billed separately.",
              "Fast 处理档位，输入不超过 272K Token；为标准档 2 倍费率，缓存与更长上下文另计。"),
        quote("gpt-6.1-sol", "openai", .usd, 2, 10, checkedAt: "2026-10-11",
              "https://developers.openai.com/api/docs/models/gpt-6.1-sol",
              "Standard API, ≤272K input tokens. Cache, longer contexts and other processing tiers have separate rates.",
              "标准 API，输入不超过 272K Token；缓存、更长上下文及其他处理档位另有报价。"),
        quote("gpt-6.1-sol", "openai", .usd, 4, 20, processing: .fast, checkedAt: "2026-10-11",
              "https://developers.openai.com/api/docs/guides/fast-mode",
              "Fast processing tier, ≤272K input tokens. 2× Standard rate; cache and longer contexts billed separately.",
              "Fast 处理档位，输入不超过 272K Token；为标准档 2 倍费率，缓存与更长上下文另计。"),
        quote("gpt-6.1-sol", "openai", .usd, 12, 60, processing: .ultrafast, checkedAt: "2026-10-11",
              "https://developers.openai.com/api/docs/pricing?context-length=short",
              "Ultrafast processing tier, ≤272K input tokens. Cache and longer contexts billed separately.",
              "Ultrafast 处理档位，输入不超过 272K Token；缓存与更长上下文另计。"),
        quote("gpt-6.2-sol", "openai", .usd, 2, 10,
              "https://developers.openai.com/api/docs/pricing?context-length=short",
              "Standard API, ≤272K input tokens. Cache, longer contexts and other processing tiers have separate rates.",
              "标准 API，输入不超过 272K Token；缓存、更长上下文及其他处理档位另有报价。"),
        quote("gpt-6.2-sol", "openai", .usd, 4, 20, processing: .fast,
              "https://developers.openai.com/api/docs/guides/fast-mode",
              "Fast processing tier, ≤272K input tokens. 2× Standard rate; cache and longer contexts billed separately.",
              "Fast 处理档位，输入不超过 272K Token；为标准档 2 倍费率，缓存与更长上下文另计。"),
        quote("gpt-6.2-sol", "openai", .usd, 12, 60, processing: .ultrafast,
              "https://developers.openai.com/api/docs/pricing?context-length=short",
              "Ultrafast processing tier, ≤272K input tokens. 6× Standard rate; cache and longer contexts billed separately.",
              "Ultrafast 处理档位，输入不超过 272K Token；为标准档 6 倍费率，缓存与更长上下文另计。"),
        quote("gpt-6.1-terra", "openai", .usd, 1, 5,
              "https://developers.openai.com/api/docs/models/gpt-6.1-terra",
              "Standard API, ≤272K input tokens. Cache, longer contexts and other processing tiers have separate rates.",
              "标准 API，输入不超过 272K Token；缓存、更长上下文及其他处理档位另有报价。"),
        quote("gpt-6.1-terra", "openai", .usd, 2, 10, processing: .fast,
              "https://developers.openai.com/api/docs/guides/fast-mode",
              "Fast processing tier, ≤272K input tokens. 2× Standard rate; cache and longer contexts billed separately.",
              "Fast 处理档位，输入不超过 272K Token；为标准档 2 倍费率，缓存与更长上下文另计。"),
        quote("gpt-6-astra", "openai", .usd, 8, 40,
              "https://developers.openai.com/api/docs/pricing?context-length=short",
              "Standard API, ≤272K input tokens. Heavy frontier tier; cache and longer contexts billed separately.",
              "标准 API，输入不超过 272K Token；重型旗舰档位，缓存与更长上下文另计。"),
        quote("gpt-6-astra", "openai", .usd, 16, 80, processing: .fast,
              "https://developers.openai.com/api/docs/guides/fast-mode",
              "Fast processing tier, ≤272K input tokens. 2× Standard rate.",
              "Fast 处理档位，输入不超过 272K Token；为标准档 2 倍费率。"),
        quote("gpt-6.2-astra", "openai", .usd, 8, 40,
              "https://developers.openai.com/api/docs/models/gpt-6.2-astra",
              "Standard API, ≤272K input tokens. Heavy frontier tier; cache and longer contexts billed separately.",
              "标准 API，输入不超过 272K Token；重型旗舰档位，缓存与更长上下文另计。"),
        quote("gpt-6.2-astra", "openai", .usd, 16, 80, processing: .fast,
              "https://developers.openai.com/api/docs/guides/fast-mode",
              "Fast processing tier, ≤272K input tokens. 2× Standard rate.",
              "Fast 处理档位，输入不超过 272K Token；为标准档 2 倍费率。"),
        quote("gpt-6.2-astra", "openai", .usd, 48, 240, processing: .ultrafast,
              "https://developers.openai.com/api/docs/pricing?context-length=short",
              "Ultrafast processing tier, ≤272K input tokens. 6× Standard rate.",
              "Ultrafast 处理档位，输入不超过 272K Token；为标准档 6 倍费率。"),

        // DeepSeek (off-peak & peak rates, verified 2026-11-28)
        quote("deepseek-flash", "deepseek", .cny, 1, 4, peakInput: 2, peakOutput: 8,
              "https://api-docs.deepseek.com/zh-cn/quick_start/pricing/",
              "Official CNY off-peak / peak rates, uncached input. Peak: weekdays 09:00–12:00 and 14:00–18:00 Beijing time, excluding Chinese public holidays.",
              "官方人民币低峰／高峰价、未缓存输入；缓存输入另计。高峰为北京时间工作日 09:00–12:00 与 14:00–18:00（中国法定节假日除外）。"),
        quote("deepseek-flash", "deepseek", .usd, 0.15, 0.60, peakInput: 0.30, peakOutput: 1.20,
              "https://api-docs.deepseek.com/quick_start/pricing/",
              "Official USD off-peak / peak rates, uncached input. Peak: weekdays 01:00–04:00 and 06:00–10:00 UTC, excluding Chinese public holidays.",
              "官方美元低峰／高峰价、未缓存输入；缓存输入另计。高峰为工作日 UTC 01:00–04:00 与 06:00–10:00（中国法定节假日除外）。"),
        quote("deepseek-v4-pro", "deepseek", .usd, 0.66, 1.98, peakInput: 1.32, peakOutput: 3.96,
              "https://api-docs.deepseek.com/quick_start/pricing/",
              "Official USD off-peak / peak rates, uncached input. Peak: weekdays 01:00–04:00 and 06:00–10:00 UTC, excluding Chinese public holidays.",
              "官方美元低峰／高峰价、未缓存输入；缓存输入另计。高峰为工作日 UTC 01:00–04:00 与 06:00–10:00（中国法定节假日除外）。"),

        // Qwen (Beijing CNY & Singapore international USD, verified 2026-11-28)
        quote("qwen3.8-flash", "qwen-cn", .cny, 0.80, 2.70,
              "https://help.aliyun.com/zh/model-studio/model-pricing",
              "Beijing, ≤1M input tokens; both thinking modes. Cached input has a separate discount. Other regions may differ.",
              "北京，输入不超过 1M Token；思考与非思考同价。缓存输入另有折扣，其他地域价格可能不同。"),
        quote("qwen3.8-flash", "qwen-intl", .usd, 0.15, 0.47,
              "https://www.alibabacloud.com/help/en/model-studio/qwen3-8-flash",
              "Singapore / international deployment; official USD quote, ≤1M input tokens. Cached input discounted separately.",
              "新加坡／国际部署，官方美元报价；输入不超过 1M Token，缓存输入另有折扣。"),
        quote("qwen4-max", "qwen-cn", .cny, 10, 30,
              "https://help.aliyun.com/zh/model-studio/model-pricing",
              "Beijing, standard uncached input. Cached input and longer contexts may have separate rates.",
              "北京，标准未缓存输入；缓存输入及更长上下文可能另有报价。"),
        quote("qwen4-max", "qwen-intl", .usd, 1.50, 4.50,
              "https://www.alibabacloud.com/help/en/model-studio/qwen4-max",
              "Singapore / international deployment; official USD quote, standard uncached input.",
              "新加坡／国际部署，官方美元报价；标准未缓存输入。"),

        // GLM (BigModel China CNY & Z.ai International USD, verified 2026-11-28)
        quote("glm-5.3-flash", "glm-cn", .cny, 0.80, 2.80,
              "https://docs.bigmodel.cn/cn/guide/start/pricing",
              "China standard general API, 1M context. Cached input and storage billed separately; not Coding Plan pricing.",
              "国内通用 API 标准价、1M 上下文；缓存命中和存储另计，不是 Coding Plan 套餐价格。"),
        quote("glm-5.3-flash", "glm-intl", .usd, 0.15, 0.50,
              "https://z.ai/",
              "Z.ai international general API, 1M context. Cached input billed separately; not Coding Plan pricing.",
              "Z.ai 国际通用 API 标准价、1M 上下文；缓存命中另计，不是 Coding Plan 套餐价格。"),
        quote("glm-5.3-flashx", "glm-cn", .cny, 2, 7,
              "https://docs.bigmodel.cn/cn/guide/start/pricing",
              "China standard general API, 1M context. Cached input and storage billed separately; not Coding Plan pricing.",
              "国内通用 API 标准价、1M 上下文；缓存命中和存储另计，不是 Coding Plan 套餐价格。"),
        quote("glm-5.3-flashx", "glm-intl", .usd, 0.37, 1.25,
              "https://z.ai/",
              "Z.ai international general API, 1M context. Cached input billed separately; not Coding Plan pricing.",
              "Z.ai 国际通用 API 标准价、1M 上下文；缓存命中另计，不是 Coding Plan 套餐价格。"),
        quote("glm-5.3", "glm-cn", .cny, 8, 28,
              "https://docs.bigmodel.cn/cn/guide/start/pricing",
              "China flagship general API, 1M context. Always engages thinking; cached input billed separately.",
              "国内旗舰通用 API 标准价、1M 上下文；始终开启思考，缓存命中另计。"),
        quote("glm-5.3", "glm-intl", .usd, 1.40, 4.40,
              "https://z.ai/",
              "Z.ai international flagship general API, 1M context. Always engages thinking; cached input billed separately.",
              "Z.ai 国际旗舰通用 API 标准价、1M 上下文；始终开启思考，缓存命中另计。"),

        // Kimi (China CNY & international USD)
        quote("kimi-k2.6", "kimi-cn", .cny, 6.5, 27, checkedAt: "2026-10-11",
              "https://platform.kimi.com/",
              "China general API, standard uncached input. Cached input has a separate price; thinking tokens are billed as output.",
              "国内通用 API、标准未缓存输入；缓存命中另有报价，思考 Token 计入输出。"),
        quote("kimi-k3", "kimi-cn", .cny, 20, 100, checkedAt: "2026-10-11",
              "https://platform.kimi.com/",
              "China general API. Cached input and cache writes by TTL have separate rates. Thinking tokens count as output.",
              "国内通用 API；缓存命中及不同 TTL 的缓存写入另有报价，思考 Token 计入输出。"),
        quote("kimi-k3.1-pro", "kimi-cn", .cny, 13, 68,
              "https://platform.kimi.com/",
              "China general API, standard uncached input. Thinking tokens are billed as output.",
              "国内通用 API、标准未缓存输入；思考 Token 计入输出。"),
        quote("kimi-k3.1-pro", "kimi-intl", .usd, 2, 10,
              "https://platform.kimi.ai/",
              "International general API, standard uncached input. Thinking tokens are billed as output.",
              "国际通用 API、标准未缓存输入；思考 Token 计入输出。"),
        quote("kimi-k3.1-pro-highspeed", "kimi-cn", .cny, 26, 136,
              "https://platform.kimi.com/",
              "China highspeed general API, standard uncached input. Thinking tokens are billed as output.",
              "国内高速通用 API、标准未缓存输入；思考 Token 计入输出。"),
        quote("kimi-k3.1-pro-highspeed", "kimi-intl", .usd, 4, 20,
              "https://platform.kimi.ai/",
              "International highspeed general API, standard uncached input. Thinking tokens are billed as output.",
              "国际高速通用 API、标准未缓存输入；思考 Token 计入输出。"),

        // Anthropic direct Messages API (verified 2026-11-28)
        quote("claude-sonnet-5-5", "anthropic", .usd, 2, 10,
              "https://platform.claude.com/docs/en/models/sonnet-5-5/overview",
              "Anthropic direct API, standard uncached input. Prompt caching and batching have separate rates; adaptive thinking tokens count as output.",
              "Anthropic 官方直连、标准未缓存输入；提示缓存与批处理另有报价，自适应思考 Token 计入输出。"),
        quote("claude-haiku-5-5", "anthropic", .usd, 0.10, 0.50,
              "https://platform.claude.com/docs/en/models/haiku-5-5/overview",
              "Anthropic direct API, ≤100K input tokens (USD 0.50 / 2.50 above 100K). Prompt caching has separate rates; thinking tokens count as output.",
              "Anthropic 官方直连，输入 ≤100K Token（超过 100K 为 USD 0.50 / 2.50）；缓存另计，思考 Token 计入输出。"),
        quote("claude-opus-5-5", "anthropic", .usd, 4, 20,
              "https://platform.claude.com/docs/en/models/overview",
              "Anthropic direct API, standard uncached input. Prompt caching and batching have separate rates; adaptive thinking tokens count as output.",
              "Anthropic 官方直连、标准未缓存输入；提示缓存与批处理另有报价，自适应思考 Token 计入输出。"),

        // Google Gemini OpenAI-compatible API (verified 2026-11-29)
        quote("gemini-3.8-flash", "gemini", .usd, 0.75, 3.75, checkedAt: "2026-11-29",
              "https://ai.google.dev/gemini-api/docs/pricing",
              "Paid tier introductory rate through 2026-12-31 (standard USD 1.50 / 7.50 from 2027-01-01). Cached input billed separately.",
              "付费档位限时推广价至 2026-12-31（2027-01-01 起恢复标准价 USD 1.50 / 7.50）；缓存另计。"),
        quote("gemini-4-hydrogen", "gemini", .usd, 1.50, 7.50, checkedAt: "2026-11-29",
              "https://ai.google.dev/gemini-api/docs/pricing",
              "Gemini API paid tier flat rate across context window. Cached input billed separately.",
              "Gemini API 付费档位统一标准价；缓存命中另计。"),
        quote("gemini-3.5-flash-lite", "gemini", .usd, 0.30, 2.50, checkedAt: "2026-11-29",
              "https://ai.google.dev/gemini-api/docs/pricing",
              "Gemini Flash-Lite budget paid tier standard uncached rate.",
              "Gemini Flash-Lite 轻量高性价比付费档位标准价。"),
        quote("gemini-3.1-flash-lite", "gemini", .usd, 0.30, 2.50, checkedAt: "2026-11-29",
              "https://ai.google.dev/gemini-api/docs/pricing",
              "Gemini Flash-Lite paid tier standard uncached rate.",
              "Gemini Flash-Lite 付费档位标准价。"),
        quote("gemini-4-neon", "gemini", .usd, 3.00, 15.00, checkedAt: "2026-11-29",
              "https://ai.google.dev/gemini-api/docs/pricing",
              "Gemini 4 Neon paid tier standard uncached rate. Cached input billed separately.",
              "Gemini 4 Neon 付费档位标准价；缓存命中另计。"),

        // Volcengine Doubao (Ark Beijing, CNY, verified 2026-11-29)
        quote("doubao-seed-2-1-turbo-260628", "volcengine", .cny, 3.00, 15.00, checkedAt: "2026-11-29",
              "https://www.volcengine.com/docs/82379/1544106",
              "Volcengine Ark standard pay-as-you-go text/multimodal rate. Cached input ¥0.60/1M.",
              "火山方舟按量计费标准价；缓存命中输入 ¥0.60 / 百万 Token。"),
        quote("doubao-seed-2-1-lite-260915", "volcengine", .cny, 0.80, 2.70, checkedAt: "2026-11-29",
              "https://www.volcengine.com/docs/82379/1544106",
              "Volcengine Ark standard pay-as-you-go rate. Cached input ¥0.16/1M; thinking tokens count as output.",
              "火山方舟按量计费标准价；缓存命中输入 ¥0.16 / 百万 Token，思考计入输出。"),
        quote("doubao-seed-2-1-pro-260915", "volcengine", .cny, 6.00, 30.00, checkedAt: "2026-11-29",
              "https://www.volcengine.com/docs/82379/1544106",
              "Volcengine Ark flagship standard pay-as-you-go rate. Cached input ¥1.20/1M.",
              "火山方舟旗舰按量计费标准价；缓存命中输入 ¥1.20 / 百万 Token。"),
        quote("doubao-seed-evolving", "volcengine", .cny, 0.80, 2.70, checkedAt: "2026-11-29",
              "https://www.volcengine.com/docs/82379/1544106",
              "Volcengine Ark rolling alias starting tier reference; check console for active snapshot billing.",
              "火山方舟滚动进化别名起步档参考价；实际计费以控制台当前指向版本为准。"),

        // Groq (USD, verified 2026-11-29)
        quote("openai/gpt-oss-120b", "groq", .usd, 0.15, 0.60, checkedAt: "2026-11-29",
              "https://groq.com/pricing",
              "GroqCloud developer pay-as-you-go rate. Prompt caching gives 50% input discount.",
              "GroqCloud 开发者按量标准价；提示缓存输入享 5 折。"),
        quote("openai/gpt-oss-20b", "groq", .usd, 0.075, 0.30, checkedAt: "2026-11-29",
              "https://groq.com/pricing",
              "GroqCloud developer pay-as-you-go rate.",
              "GroqCloud 开发者按量标准价。"),
        quote("qwen/qwen3.8-27b", "groq", .usd, 0.80, 4.00, checkedAt: "2026-11-29",
              "https://groq.com/pricing",
              "GroqCloud developer pay-as-you-go rate.",
              "GroqCloud 开发者按量标准价。"),
        quote("llama-3.3-70b-versatile", "groq", .usd, 0.59, 0.79, checkedAt: "2026-11-29",
              "https://groq.com/pricing",
              "Historical developer reference; Groq may require enterprise access for Llama 3.3 70B.",
              "历史开发者参考价；Groq 当前可能对 Llama 3.3 70B 要求企业授权。"),

        // Cerebras (USD, verified 2026-11-29)
        quote("gpt-oss-120b", "cerebras", .usd, 0.35, 0.75, checkedAt: "2026-11-29",
              "https://www.cerebras.ai/pricing",
              "Cerebras Developer Pay-As-You-Go tier.",
              "Cerebras 开发者按量计费标准价。"),
        quote("qwen-3.8-27b", "cerebras", .usd, 0.99, 1.49, checkedAt: "2026-11-29",
              "https://www.cerebras.ai/pricing",
              "Cerebras Developer Pay-As-You-Go tier.",
              "Cerebras 开发者按量计费标准价。"),
        quote("llama-3.3-70b", "cerebras", .usd, 0.85, 1.20, checkedAt: "2026-11-29",
              "https://www.cerebras.ai/pricing",
              "Cerebras shared inference reference rate.",
              "Cerebras 共享推理参考价。"),

        // OpenRouter (USD, verified 2026-11-29)
        quote("google/gemini-3.1-flash-lite", "openrouter", .usd, 0.30, 2.50, checkedAt: "2026-11-29",
              "https://openrouter.ai/models",
              "OpenRouter upstream reference; actual rate depends on selected routing provider.",
              "OpenRouter 上游参考价；实际费率取决于路由到的托管节点。"),
        quote("openai/gpt-6-sol", "openrouter", .usd, 2.00, 10.00, checkedAt: "2026-11-29",
              "https://openrouter.ai/models",
              "OpenRouter standard routing reference; actual rate depends on upstream provider.",
              "OpenRouter 标准路由参考价；实际费率取决于上游托管节点。"),
        quote("anthropic/claude-sonnet-5.5", "openrouter", .usd, 2.00, 10.00, checkedAt: "2026-11-29",
              "https://openrouter.ai/models",
              "OpenRouter standard routing reference; actual rate depends on upstream provider.",
              "OpenRouter 标准路由参考价；实际费率取决于上游托管节点。"),
        quote("deepseek/deepseek-v4.1-flash", "openrouter", .usd, 0.15, 0.60, checkedAt: "2026-11-29",
              "https://openrouter.ai/models",
              "OpenRouter upstream reference; actual rate varies by provider.",
              "OpenRouter 上游参考价；实际费率随托管节点浮动。"),

        // SiliconFlow (CNY, verified 2026-11-29)
        quote("deepseek-ai/DeepSeek-V4.1-Flash", "siliconflow", .cny, 1.00, 4.00,
              peakInput: 2.00, peakOutput: 8.00, checkedAt: "2026-11-29",
              "https://cloud.siliconflow.cn/models",
              "SiliconFlow off-peak (02:00–08:00 CST) ¥1/¥4; regular hours ¥2/¥8. Cached input billed separately.",
              "硅基流动空闲时段（02:00–08:00）¥1/¥4；常规时段 ¥2/¥8，缓存命中另计。"),
        quote("deepseek-ai/DeepSeek-V3.2", "siliconflow", .cny, 4.00, 6.00, checkedAt: "2026-11-29",
              "https://cloud.siliconflow.cn/models",
              "SiliconFlow standard uncached rate. Cached input ¥0.40/1M.",
              "硅基流动标准未缓存价；缓存命中输入 ¥0.40 / 百万 Token。"),
        quote("Qwen/Qwen3.8-27B", "siliconflow", .cny, 1.80, 10.80, checkedAt: "2026-11-29",
              "https://cloud.siliconflow.cn/models",
              "SiliconFlow standard uncached reference rate.",
              "硅基流动标准未缓存参考价。"),
        quote("Qwen/Qwen3.6-35B-A3B", "siliconflow", .cny, 0.40, 2.40, checkedAt: "2026-11-29",
              "https://cloud.siliconflow.cn/models",
              "SiliconFlow ≤128K context tier reference rate.",
              "硅基流动 128K 以内上下文参考价。"),
        quote("zai-org/GLM-5.3-Flash", "siliconflow", .cny, 0.50, 2.00, checkedAt: "2026-11-29",
              "https://cloud.siliconflow.cn/models",
              "SiliconFlow hosted reference rate; check console for latest tier.",
              "硅基流动托管参考价；最新费率以控制台为准。"),
        quote("zai-org/GLM-5.3", "siliconflow", .cny, 4.00, 18.00, checkedAt: "2026-11-29",
              "https://cloud.siliconflow.cn/models",
              "SiliconFlow hosted reference rate; check console for latest tier.",
              "硅基流动托管参考价；最新费率以控制台为准。"),
        quote("deepseek-ai/DeepSeek-V4-Pro", "siliconflow", .cny, 7.00, 28.00, checkedAt: "2026-11-29",
              "https://cloud.siliconflow.cn/models",
              "SiliconFlow hosted reference rate; check console for latest tier.",
              "硅基流动托管参考价；最新费率以控制台为准。"),
        quote("Pro/moonshotai/Kimi-K2.6", "siliconflow", .cny, 6.50, 27.00, checkedAt: "2026-11-29",
              "https://cloud.siliconflow.cn/models",
              "SiliconFlow Pro hosted reference rate.",
              "硅基流动 Pro 通道参考价。"),
        quote("tencent/Hy4-preview", "siliconflow", .cny, 6.00, 18.00, checkedAt: "2026-11-29",
              "https://cloud.siliconflow.cn/models",
              "SiliconFlow standard uncached rate. Cached input ¥0.30/1M.",
              "硅基流动标准未缓存价；缓存命中输入 ¥0.30 / 百万 Token。"),
        quote("meituan-longcat/LongCat-2.0", "siliconflow", .cny, 5.00, 20.00, checkedAt: "2026-11-29",
              "https://cloud.siliconflow.cn/models",
              "SiliconFlow standard uncached rate. Cached input ¥0.10/1M.",
              "硅基流动标准未缓存价；缓存命中输入 ¥0.10 / 百万 Token。")
    ]

    static func display(_ settings: AppSettings) -> AnalysisPriceDisplay? {
        guard let route = settings.analysisStandardRoute,
              let model = AnalysisModelCatalog.model(settings.analysisModel, service: settings.reasoningService) else { return nil }
        let currency: AnalysisCurrency = settings.language.usesChinese ? .cny : .usd
        let processing = settings.analysisProcessing
        let candidates = quotes.filter { $0.model.lowercased() == model.id.lowercased() && $0.route == route && $0.processing == processing }
        guard let quote = candidates.first(where: { $0.currency == currency }) ?? candidates.first else { return nil }
        return .init(quote: quote, currency: currency)
    }
}
