import SwiftUI

/// A compact, shared metrics block. The same selection and price snapshots power
/// onboarding and Settings; the popover retains source, date and billing scope.
struct AnalysisMetrics: View {
    let settings: AppSettings
    @State private var showDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var reference: AnalysisConfiguration? { AnalysisConfigurations.selection(settings) }
    private var sample: AnalysisPerformanceSample? { AnalysisPerformance.selection(settings).matchingSample }
    private var estimate: AnalysisPerformance.ProcessingEstimate? {
        reference == nil && sample == nil ? AnalysisPerformance.estimatedRange(settings) : nil
    }
    private var isEstimate: Bool { reference?.kind == .estimate || estimate != nil }
    private var price: AnalysisPriceDisplay? { AnalysisPricing.display(settings) }
    private var displayedTTFT: String? {
        if let reference { return reference.ttft }
        if let sample { return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), sample.firstTokenSeconds) }
        if let estimate { return estimate.ttft }
        return nil
    }
    private var displayedSpeed: String? {
        if let reference { return reference.speed }
        if let sample { return String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), sample.tokensPerSecond) }
        if let estimate { return estimate.speed }
        return nil
    }
    private var isDiscouragedForRealTime: Bool { AnalysisPerformance.isDiscouragedForRealTime(settings) }
    private var showOpenSourceThinkingCaveat: Bool {
        settings.reasoningService.usesOpenSourceThinkingCaveat && settings.analysisThinking != .disabled
    }
    private func b(_ en: String, _ zh: String) -> String { ServiceGuide.text(en, zh, settings.language) }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isDiscouragedForRealTime {
                Label(b("Too slow for real-time Q&A; suited to complex questions asked by hand.",
                        "思考耗时长，首答与速度不适合实时问答，仅建议复杂难题手动选用。"),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(LC.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("analysis-realtime-discouraged")
            }
            // Three cells with the same structure: label, value, tier.
            HStack(alignment: .top, spacing: 0) {
                metricCell(title: b("First token", "首 Token 延迟")) { latencyValue } tier: { latencyTier }
                cellDivider
                metricCell(title: b("Generation speed", "生成速度")) { generationValue } tier: { generationTier }
                cellDivider
                metricCell(title: price == nil ? b("API price", "API 价格")
                                                : b("Input / output · per 1M tokens", "输入 / 输出 · 每百万 Token")) { priceValues } tier: { priceTier }
            }
            .fixedSize(horizontal: false, vertical: true)
            Divider().opacity(0.6)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                sourceAttribution.lineLimit(1).truncationMode(.tail).help(fullCaveat)
                Image(systemName: "info.circle").font(.system(size: 10)).foregroundStyle(.tertiary)
                    .help(fullCaveat).accessibilityLabel(fullCaveat)
                Spacer(minLength: 8)
                Button(b("Sources & pricing", "数据与计费说明")) { showDetails = true }
                    .buttonStyle(.plain).foregroundStyle(LC.accent).fixedSize()
                    .popover(isPresented: $showDetails, arrowEdge: .bottom) { details.padding(18).frame(width: 390) }
                    .accessibilityIdentifier("analysis-reference-details")
            }.font(.system(size: 10)).foregroundStyle(.secondary)
        }.accessibilityIdentifier("analysis-performance")
    }

    private func metricCell<Value: View, Tier: View>(title: String, @ViewBuilder value: () -> Value,
                                                      @ViewBuilder tier: () -> Tier) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            value().frame(height: 24, alignment: .leading)
            tier().font(.system(size: 10, weight: .medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
    private var cellDivider: some View {
        Rectangle().fill(LC.hairline).frame(width: 1).padding(.vertical, 2).padding(.horizontal, 14)
    }

    /// How to read the numbers. Kept out of the card body (hover the source line, or open the
    /// details) so the figures stay the focus; the details popover repeats it in full.
    private var caveat: String {
            isEstimate
                 ? (settings.isOpenAIAnalysis
                    ? b("Estimated range derived from the Standard public snapshot, not a measurement. Actual speed depends on network, region, load and request length.",
                        "以上为基于 Standard 公开快照推算的加速档位估算区间，非实测；实际速度受网络、地区、负载及请求长度影响。")
                    : b("Estimated reference range from public documentation, not a local measurement. Actual speed depends on network, region, load and request length.",
                        "以上为公开资料参考估算区间，非本机实测；实际速度受网络、地区、负载及请求长度影响。"))
                 : showOpenSourceThinkingCaveat
                 ? b("With thinking on in open-source models, the visible answer may arrive much later than the first token. Public snapshot only; actual speed depends on network, region, load and request content.",
                     "开源模型开启思考后，回答文字可能明显晚于首 Token；以上为公开快照参考（非本机实测），实际速度受网络、地区、负载及请求内容影响。")
                 : b("Public snapshot for reference only, not a local measurement. Actual speed depends on network, region, load and request length.",
                     "以上为公开快照参考，非本机实测；实际速度受网络、地区、负载及请求长度影响。")
    }
    /// The caveat plus the peak-hour note and benchmark notes that used to take their own lines.
    private var fullCaveat: String {
        var parts = [caveat]
        if let peakNote = price?.peakNote(settings.language) { parts.append(peakNote) }
        return parts.joined(separator: "\n")
    }

    @ViewBuilder private var sourceAttribution: some View {
        if let reference {
            if reference.kind == .community {
                Text(b("Community reference · ", "社区参考 · ") + reference.date)
            } else if reference.kind == .estimate {
                if let url = URL(string: reference.sourceURL) {
                    HStack(spacing: 4) {
                        Link(reference.source, destination: url)
                        Text("· " + reference.date + b(" · Estimated from Standard", " · 基于 Standard 估算"))
                    }
                } else {
                    Text(b("Estimated from Standard · ", "基于 Standard 估算 · ") + reference.date)
                }
            } else if let url = URL(string: reference.sourceURL) {
                HStack(spacing: 4) {
                    Link(reference.source, destination: url)
                    Text("· " + reference.date + b(" · Public snapshot", " · 公开快照"))
                }
            }
        } else if let sample {
            if sample.productReference {
                Text(b("Community reference · ", "社区参考 · ") + sample.capturedAt)
            } else if let url = URL(string: sample.url) {
                HStack(spacing: 4) {
                    Link(sample.source, destination: url)
                    Text("· " + sample.capturedAt + b(" · Public snapshot", " · 公开快照"))
                }
            }
        } else if let estimate {
            let suffix = settings.isOpenAIAnalysis
                ? b(" · Estimated from Standard", " · 基于 Standard 估算")
                : b(" · Estimate", " · 参考估算")
            if let url = URL(string: estimate.sourceURL) {
                HStack(spacing: 4) {
                    Link(estimate.source, destination: url)
                    Text("· " + estimate.date + suffix)
                }
            } else {
                Text(estimate.source + " · " + estimate.date + suffix)
            }
        } else if settings.reasoningService == .ollama {
            Text(b("Ollama · Local inference (depends on local hardware)", "Ollama · 本地推理（速度取决于本地硬件）"))
        } else {
            Text(b("No data for this configuration", "暂无同配置数据"))
        }
    }
    // MARK: Values

    private var latencyValue: some View {
        valueText(displayedTTFT, suffix: " s", latency: true)
    }
    private var generationValue: some View {
        valueText(displayedSpeed, suffix: " tok/s", latency: false)
    }
    @ViewBuilder private func valueText(_ raw: String?, suffix: String, latency: Bool) -> some View {
        if let value = MetricDisplayFormat.value(raw, latency: latency), value.contains("–") {
            // Ranges (estimates) are plain text: the digit roller animates single numbers only.
            Text(value + suffix).font(.system(size: 18, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.opacity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: value)
        } else if let value = MetricDisplayFormat.value(raw, latency: latency) {
            StaggeredBlurNumber(value, suffix: suffix, size: 18, leadingAligned: true, compactWidth: true)
                .lineLimit(1).minimumScaleFactor(0.7)
        } else if settings.reasoningService == .ollama {
            Text(b("Depends on hardware", "取决于本地硬件")).font(.system(size: 13, weight: .semibold))
        } else {
            Text(b("No data", "暂无同配置数据")).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var priceValues: some View {
        if let price {
            HStack(alignment: .lastTextBaseline, spacing: 3) {
                StaggeredBlurNumber(String(format: "%.2f", price.input), prefix: price.currency.symbol, size: 18,
                                    integerPlaces: 2, leadingAligned: true, compactWidth: true)
                Text("/").font(.system(size: 14)).foregroundStyle(.tertiary)
                StaggeredBlurNumber(String(format: "%.2f", price.output), prefix: price.currency.symbol, size: 18,
                                    integerPlaces: 2, leadingAligned: true, compactWidth: true)
            }
            .fixedSize()
            .accessibilityLabel(b("Input ", "输入 ") + price.currency.symbol + String(format: "%.2f", price.input)
                                + b(", output ", "，输出 ") + price.currency.symbol + String(format: "%.2f", price.output))
        } else if settings.reasoningService == .ollama {
            Text(b("Local · free", "本地运行 · 免费")).font(.system(size: 14, weight: .semibold)).foregroundStyle(LC.success)
        } else {
            Text(b("Not verified", "价格待确认")).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    // MARK: Tiers (same thresholds as AnalysisMetricTier; shown as a coloured word)

    private var latencyTier: some View {
        tierLabel(displayedTTFT.flatMap { AnalysisMetricTier.range($0, classify: AnalysisMetricTier.latency) },
                  span: displayedTTFT.flatMap { tierSpan($0, classify: AnalysisMetricTier.latency) },
                  explanation: b("First-token reference: fast ≤1.5 s; moderate >1.5–3.5 s; slow >3.5 s.",
                                 "首 Token 参考：很快 ≤1.5 秒；中等 >1.5–3.5 秒；较慢 >3.5 秒。"))
    }
    private var generationTier: some View {
        tierLabel(displayedSpeed.flatMap { AnalysisMetricTier.range($0, classify: AnalysisMetricTier.generation) },
                  span: displayedSpeed.flatMap { tierSpan($0, classify: AnalysisMetricTier.generation) },
                  explanation: b("Generation reference: fast ≥100 tok/s; moderate ≥50 and <100; slow <50.",
                                 "生成速度参考：很快 ≥100 tok/s；中等 ≥50 且 <100；较慢 <50。"))
    }
    private var priceTier: some View {
        // Rated on the provider's original quote, not the converted display amount, so a model's
        // tier does not change with the display currency.
        tierLabel(price.flatMap { AnalysisMetricTier.price($0.quote.output, currency: $0.quote.currency) },
                  explanation: price?.quote.currency == .cny
                    ? b("Rated by the provider's output price per million tokens (CNY quote): inexpensive ≤¥10; moderate >¥10–70; expensive >¥70.",
                        "按服务商人民币报价的每百万输出 Token 单价分档：便宜 ≤¥10；适中 >¥10–70；昂贵 >¥70。")
                    : b("Rated by the provider's output price per million tokens (USD quote): inexpensive ≤$1.5; moderate >$1.5–10; expensive >$10.",
                        "按服务商美元报价的每百万输出 Token 单价分档：便宜 ≤$1.5；适中 >$1.5–10；昂贵 >$10。"))
    }
    /// The better and worse tier a range's two ends fall in (e.g. 1.4–2.3 s: fast and moderate).
    private func tierSpan(_ text: String, classify: (Double?) -> AnalysisMetricTier?) -> (AnalysisMetricTier, AnalysisMetricTier)? {
        guard let bounds = AnalysisMetricTier.bounds(text),
              let a = classify(bounds.lowerBound), let b = classify(bounds.upperBound), a != b else { return nil }
        let rank: [AnalysisMetricTier] = [.fast, .steady, .slow]
        return (rank.firstIndex(of: a) ?? 0) <= (rank.firstIndex(of: b) ?? 0) ? (a, b) : (b, a)
    }
    @ViewBuilder private func tierLabel(_ tier: AnalysisMetricTier?, span: (AnalysisMetricTier, AnalysisMetricTier)? = nil,
                                        explanation: String) -> some View {
        if tier == .uncertain, let span {
            // A range across two tiers names both ends instead of "undecided".
            let (better, betterColor) = tierStyle(span.0)
            let (worse, worseColor) = tierStyle(span.1)
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    Circle().fill(betterColor).frame(width: 6, height: 6)
                    Circle().fill(worseColor).frame(width: 6, height: 6)
                }
                Text(better + "～" + worse).foregroundStyle(.secondary)
            }
            .help(explanation + b(" The range spans two tiers.", " 区间跨越两个档位。"))
        } else if let tier {
            let (text, color) = tierStyle(tier)
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(text).foregroundStyle(color == .secondary ? Color.secondary : color)
            }
            .help(explanation + (isEstimate ? b(" Estimated range, not measured.", " 估算区间，非实测。") : ""))
        } else {
            Text(" ").accessibilityHidden(true) // keeps the three cells the same height
        }
    }
    private func tierStyle(_ tier: AnalysisMetricTier) -> (String, Color) {
        switch tier {
        case .fast: return (b("Fast", "很快"), LC.success)
        case .steady: return (b("Moderate", "中等"), .secondary)
        case .slow: return (b("Slow", "较慢"), LC.warning)
        case .inexpensive: return (b("Inexpensive", "便宜"), LC.success)
        case .moderatePrice: return (b("Moderate", "适中"), .secondary)
        case .expensive: return (b("Expensive", "昂贵"), LC.warning)
        case .uncertain: return (b("Spans tiers", "档位待定"), .secondary)
        }
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(b("Reference data", "参考数据")).font(.headline)
            Text(caveat).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text((OnboardingAnalysisChoice.displayName(settings) ?? settings.analysisModel) + " · " + settings.analysisThinking.displayName(settings.language))
            if let reference {
                Text(reference.source + " · " + reference.date)
                Text(reference.presentation).foregroundStyle(.secondary)
                Text(reference.basis).foregroundStyle(.secondary)
                Text(reference.limits).foregroundStyle(.secondary)
                if let url = URL(string: reference.sourceURL), !reference.sourceURL.isEmpty {
                    Link(b("Reference basis", "参考依据"), destination: url)
                }
            } else if let sample {
                Text(sample.source + " · " + sample.capturedAt)
                Text(sample.sourceKind.label(settings.language)).foregroundStyle(.secondary)
                Text(sample.method).foregroundStyle(.secondary)
                if let url = URL(string: sample.url), !sample.url.isEmpty {
                    Link(b("Reference basis", "参考依据"), destination: url)
                }
            } else if let estimate {
                Text(estimate.source + " · " + estimate.date)
                Text(b(estimate.basisEN, estimate.basisZH)).foregroundStyle(.secondary)
                if let url = URL(string: estimate.sourceURL), !estimate.sourceURL.isEmpty {
                    Link(b("Reference basis", "参考依据"), destination: url)
                }
            } else { Text(b("No data for this exact model, effort, processing tier and endpoint.", "当前模型、推理档位、处理档位及端点暂无同配置数据。")) }
            if settings.analysisModel == "kimi-k2.6", settings.analysisThinking == .enabled, let seconds = sample?.firstAnswerSeconds {
                Text(b("Historical AA workload: first visible answer ≈ \(String(format: "%.2f", seconds)) s with thinking on; a benchmark reference, not a guaranteed wait.",
                       "AA 历史测试中，开启思考的首个可见回答约 \(String(format: "%.2f", seconds)) 秒；仅代表该测试口径，不是固定等待时间。"))
                    .foregroundStyle(LC.warning)
            }
            if let peakNote = price?.peakNote(settings.language) { Text(peakNote).foregroundStyle(.secondary) }
            Divider()
            Text(b("Price per 1,000,000 tokens", "每 100 万 Token 价格")).font(.headline)
            if let price {
                if let peakIn = price.quote.peakInput, let peakOut = price.quote.peakOutput {
                    Text(b("Original quote: ", "原始报价：") + "\(price.quote.currency.rawValue) \(price.quote.input) / \(price.quote.output)" + b(" (off-peak) · ", "（低峰）· ") + "\(price.quote.currency.rawValue) \(peakIn) / \(peakOut)" + b(" (peak)", "（高峰）"))
                } else {
                    Text(b("Original quote: ", "原始报价：") + "\(price.quote.currency.rawValue) \(price.quote.input) / \(price.quote.output)" + b(" · input / output", " · 输入 / 输出"))
                }
                Text(price.quote.conditions(settings.language)).foregroundStyle(.secondary)
                Link(b("Provider pricing · snapshot ", "服务商计费 · 价格快照 ") + price.quote.checkedAt, destination: URL(string: price.quote.sourceURL)!)
                if let fx = price.exchangeRate {
                    Text(b("Converted for display: 1 USD = ", "展示金额按汇率换算：1 USD = ") + String(format: "%.6f CNY", fx.cnyPerUSD))
                    Link("ECB · " + fx.date, destination: URL(string: fx.sourceURL)!)
                } else { Text(b("Shown in the provider’s original currency.", "当前按服务商原币种展示。")) }
            } else { Text(b("Price not verified for this model and endpoint. Check your provider's billing page.", "该模型与端点的价格待确认，请查阅服务商计费页面。")) }
            Text(b("Deeper thinking can consume more output tokens. Equal unit prices do not mean equal request cost.", "更深推理可能消耗更多输出 Token；相同单价不代表相同请求成本。"))
                .foregroundStyle(.secondary)
        }.font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

struct AnalysisPerformanceCard: View {
    let settings: AppSettings
    var onboarding = false
    var body: some View {
        AnalysisMetrics(settings: settings).padding(12).lcWell(radius: LC.Radius.control + 2)
    }
}

/// Presentation only; ratings continue to use the original reference values.
enum MetricDisplayFormat {
    static func value(_ raw: String?, latency: Bool) -> String? {
        guard let raw else { return nil }
        let parts = raw.components(separatedBy: "–")
        let formatted = parts.compactMap { part -> String? in
            guard let value = Decimal(string: part.trimmingCharacters(in: .whitespaces), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
            var input = value
            var output = Decimal()
            NSDecimalRound(&output, &input, latency ? 1 : 0, latency ? .plain : .down)
            return String(format: latency ? "%.1f" : "%.0f", locale: Locale(identifier: "en_US_POSIX"), NSDecimalNumber(decimal: output).doubleValue)
        }
        return formatted.count == parts.count ? formatted.joined(separator: "–") : raw
    }
}
