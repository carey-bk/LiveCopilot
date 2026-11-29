import SwiftUI

/// Shared selection and request settings for onboarding and Services.
struct OnboardingAnswerConfiguration: View {
    @ObservedObject var coordinator: AppCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var settings: AppSettings { coordinator.settings }
    private func b(_ en: String, _ zh: String) -> String { ServiceGuide.text(en, zh, settings.language) }
    private var activeProvider: ReasoningService {
        settings.reasoningService == .sharedOpenAI ? .separateOpenAI : settings.reasoningService
    }
    private var currentModel: AnalysisModel? {
        AnalysisModelCatalog.model(settings.analysisModel, service: settings.reasoningService)
    }
    private var hasDeprecation: Bool {
        currentModel?.deprecationNotice(settings.language) != nil
    }
    /// Settings shows this as a regular settings card; onboarding keeps its numbered step.
    var settingsStyle = false
    /// Optional readiness badge shown in the Settings card header.
    var status: (text: String, tone: LC.Tone)? = nil

    var body: some View {
        if settingsStyle {
            LCSettingsCard(b("Answer model", "回答模型"),
                           subtitle: b("The provider and model that write answers.", "生成回答所用的服务商和模型。"),
                           systemImage: "sparkles", tone: .pink, status: status) {
                configuration
            }
            .accessibilityIdentifier("onboarding-answer-configuration")
        } else {
            OnboardingServiceSection(number: 1, title: b("Choose & configure your answer model", "选择与配置回答模型"), showsBorder: false) {
                configuration
            }
            .accessibilityIdentifier("onboarding-answer-configuration")
        }
    }

    @ViewBuilder private var configuration: some View {
        VStack(alignment: .leading, spacing: settingsStyle ? 14 : 10) {
            if settingsStyle {
                // Settings: every provider visible at once, grouped; the chosen one is described below.
                AnalysisProviderGrid(selected: activeProvider, language: settings.language,
                                     select: { coordinator.settings.selectRecommendedAnalysisService($0) })
                    .accessibilityIdentifier("onboarding-analysis-provider")
                Text(AnalysisModelCatalog.description(for: settings.reasoningService, language: settings.language))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("analysis-provider-description")
            } else {
                providerRow
                Text(AnalysisModelCatalog.description(for: settings.reasoningService, language: settings.language))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("analysis-provider-description")
            }
            if settings.reasoningService == .compatible {
                Divider()
                OnboardingCompatibleConnection(coordinator: coordinator)
            } else {
                Divider()
                AnalysisModelFields(
                    settings: $coordinator.settings,
                    settingsStyle: settingsStyle,
                    discoveredModels: coordinator.discoveredAnalysisModels[settings.reasoningService] ?? [],
                    discoveringModels: coordinator.discoveringAnalysisModels,
                    discoveryError: coordinator.modelDiscoveryError,
                    refreshModels: settings.reasoningService.supportsModelDiscovery ? {
                        Task { _ = try? await coordinator.refreshDiscoveredAnalysisModels() }
                    } : nil,
                    accessory: settingsStyle ? AnyView(recommendationControl) : nil
                )
                if settingsStyle {
                    AnalysisMetrics(settings: settings)
                        .padding(12)
                        .lcWell(radius: LC.Radius.control + 2)
                } else {
                    Divider()
                    AnalysisMetrics(settings: settings)
                }
            }
        }
    }

    private var providerRow: some View {
        HStack(spacing: 10) {
            Text(b("Provider", "AI 服务商"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()
            AnalysisProviderMenu(
                selected: activeProvider,
                language: settings.language,
                select: { coordinator.settings.selectRecommendedAnalysisService($0) }
            )
            .accessibilityIdentifier("onboarding-analysis-provider")
            // The shared-key choice lives with the API key (CredentialEditor), where it belongs.
            Spacer(minLength: 6)
            if settings.reasoningService != .compatible {
                recommendationControl
            }
        }
    }

    @ViewBuilder private var recommendationControl: some View {
        if settings.usesRecommendedAnalysis && !hasDeprecation {
            LCPill(text: b("Recommended", "推荐配置"), tone: .success, systemImage: "checkmark.circle.fill")
                .fixedSize()
                .accessibilityIdentifier("analysis-recommendation-badge")
        } else if !settings.usesRecommendedAnalysis, AnalysisModelCatalog.recommended(for: settings.reasoningService) != nil {
            Button {
                coordinator.settings.applyAnalysisRecommendation()
            } label: {
                Text(b("Restore recommended", "恢复推荐配置"))
            }
            .buttonStyle(LCButtonStyle(kind: .secondary, compact: true))
            .fixedSize()
            .accessibilityIdentifier("apply-analysis-recommendation")
        }
    }
}

/// Provider order, grouping and names, shared by the Settings grid and the onboarding menu.
enum AnalysisProviderDirectory {
    struct Group: Identifiable {
        let id: String
        let title: (String, String)
        let services: [ReasoningService]
    }
    static let groups: [Group] = [
        Group(id: "global", title: ("Global models", "国际模型"), services: [.separateOpenAI, .anthropic, .gemini]),
        Group(id: "china", title: ("China models", "国内模型"), services: [.deepSeek, .qwen, .glm, .kimi, .volcengine]),
        Group(id: "fast", title: ("Fast inference & gateways", "高速推理与聚合"), services: [.openRouter, .groq, .cerebras, .siliconFlow]),
        Group(id: "local", title: ("Local & custom", "本地与自定义"), services: [.ollama, .compatible]),
    ]
    /// Tile label: the brand alone, so tiles stay narrow; the full name is in the tooltip.
    static func shortTitle(for service: ReasoningService, language: AppLanguage) -> String {
        func b(_ en: String, _ zh: String) -> String { ServiceGuide.text(en, zh, language) }
        switch service {
        case .glm: return "GLM"
        case .kimi: return "Kimi"
        case .volcengine: return b("Volcengine", "火山引擎")
        case .siliconFlow: return b("SiliconFlow", "硅基流动")
        case .ollama: return "Ollama"
        case .compatible: return b("Custom API", "自定义接口")
        default: return title(for: service, language: language)
        }
    }
    static func title(for service: ReasoningService, language: AppLanguage) -> String {
        func b(_ en: String, _ zh: String) -> String { ServiceGuide.text(en, zh, language) }
        switch service {
        case .sharedOpenAI, .separateOpenAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Gemini"
        case .deepSeek: return "DeepSeek"
        case .qwen: return "Qwen"
        case .glm: return "GLM · Zhipu"
        case .kimi: return "Kimi · Moonshot"
        case .volcengine: return b("Volcengine · Doubao", "火山引擎 · 豆包")
        case .openRouter: return "OpenRouter"
        case .groq: return "Groq"
        case .cerebras: return "Cerebras"
        case .siliconFlow: return b("SiliconFlow", "硅基流动 · SiliconFlow")
        case .ollama: return b("Ollama · Local", "Ollama · 本地")
        case .compatible: return b("Custom compatible API", "自定义兼容接口")
        }
    }
}

/// Settings: all providers visible, grouped by kind with the group name on the left. Tiles wrap
/// with the window width, so adding a provider to a group never needs a layout change.
struct AnalysisProviderGrid: View {
    let selected: ReasoningService
    let language: AppLanguage
    let select: (ReasoningService) -> Void
    private func b(_ en: String, _ zh: String) -> String { ServiceGuide.text(en, zh, language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(b("Provider", "AI 服务商"))
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(AnalysisProviderDirectory.groups) { group in
                    HStack(alignment: .top, spacing: 14) {
                        Text(b(group.title.0, group.title.1))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(2).frame(width: 92, alignment: .leading)
                            .padding(.top, 8)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 8, alignment: .leading)],
                                  alignment: .leading, spacing: 8) {
                            ForEach(group.services) { tile($0) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .lcAnimation(LC.Motion.quick, value: selected)
    }

    private func tile(_ service: ReasoningService) -> some View {
        let chosen = selected == service
        let custom = service == .compatible
        let shape = RoundedRectangle(cornerRadius: LC.Radius.control, style: .continuous)
        return Button { select(service) } label: {
            HStack(spacing: 7) {
                if custom {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary).frame(width: 16, height: 16)
                } else {
                    AnalysisProviderLogo(service: service, size: 16)
                }
                Text(AnalysisProviderDirectory.shortTitle(for: service, language: language))
                    .font(.system(size: 12, weight: chosen ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                if chosen {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(LC.accent)
                }
            }
            .padding(.horizontal, 9).frame(height: 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(chosen ? LC.accent.opacity(0.10) : LC.fillSubtle, in: shape)
            .overlay {
                if custom && !chosen {
                    shape.strokeBorder(LC.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                } else {
                    shape.strokeBorder(chosen ? LC.accent.opacity(0.55) : LC.hairline, lineWidth: chosen ? 1.5 : 1)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(AnalysisProviderDirectory.title(for: service, language: language) + "\n"
              + AnalysisModelCatalog.description(for: service, language: language))
        .accessibilityLabel(AnalysisProviderDirectory.title(for: service, language: language))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("analysis-provider-" + service.rawValue)
    }
}

/// Onboarding keeps a compact menu in its narrower step panel, in the same order and groups.
private struct AnalysisProviderMenu: View {
    let selected: ReasoningService
    let language: AppLanguage
    let select: (ReasoningService) -> Void
    private func title(for service: ReasoningService) -> String { AnalysisProviderDirectory.title(for: service, language: language) }

    var body: some View {
        Menu {
            ForEach(Array(AnalysisProviderDirectory.groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 { Divider() }
                ForEach(group.services) { item($0) }
            }
        } label: {
            HStack(spacing: 7) {
                AnalysisProviderLogo(service: selected, size: 15)
                Text(title(for: selected)).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
        }
        .fixedSize()
    }

    private func item(_ service: ReasoningService) -> some View {
        Button { select(service) } label: {
            if selected == service { Label(title(for: service), systemImage: "checkmark") }
            else { Text(title(for: service)) }
        }
    }
}

struct AnalysisModelFields: View {
    @Binding var settings: AppSettings
    var settingsStyle = true
    var discoveredModels: [String] = []
    var discoveringModels = false
    var discoveryError: String? = nil
    var refreshModels: (() -> Void)? = nil
    /// Settings: shown at the trailing end of the model row (the recommendation status).
    var accessory: AnyView? = nil
    @State private var showCustomModelID = false
    private func b(_ en: String, _ zh: String) -> String { ServiceGuide.text(en, zh, settings.language) }
    private var knownModels: [AnalysisModel] { AnalysisModelCatalog.models(for: settings.reasoningService) }
    private var currentCatalogModel: AnalysisModel? {
        AnalysisModelCatalog.model(settings.analysisModel, service: settings.reasoningService)
    }
    private var isCustomModel: Bool {
        !settings.analysisModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && currentCatalogModel == nil
    }
    private var model: Binding<String> {
        Binding(get: { settings.analysisModel }, set: { settings.selectAnalysisModel($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
    }
    private var ollamaBaseURL: Binding<String> {
        Binding(
            get: { settings.ollamaConnection.baseURL },
            set: { settings.ollamaConnection.baseURL = $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        )
    }
    private var hasModelMenu: Bool { !knownModels.isEmpty || !discoveredModels.isEmpty }
    @ViewBuilder private var modelPickerControl: some View {
        if hasModelMenu {
            HStack(spacing: 6) {
                Text(b("Model", "模型")).foregroundStyle(.secondary).fixedSize()
                modelMenu
            }
        }
    }
    @ViewBuilder private var modelMenu: some View {
            HStack(spacing: 6) {
                Menu {
                    if !discoveredModels.isEmpty {
                        Section(b(settings.reasoningService == .ollama ? "Installed in Ollama" : "Fetched from /models",
                                  settings.reasoningService == .ollama ? "本机 Ollama 已下载" : "从 /models 拉取")) {
                            ForEach(discoveredModels.prefix(40), id: \.self) { id in
                                Button { settings.selectAnalysisModel(id) } label: {
                                    if settings.analysisModel == id { Label(id, systemImage: "checkmark") }
                                    else { Text(id) }
                                }
                            }
                        }
                        if !knownModels.isEmpty { Divider() }
                    }
                    let recommendedModels = knownModels.filter { AnalysisConfigurations.modelIsRecommended($0.id) }
                    ForEach(recommendedModels) { modelOption($0) }
                    let others = knownModels.filter { !AnalysisConfigurations.modelIsRecommended($0.id) }
                    if !others.isEmpty {
                        Menu(b("More models (manual)", "更多模型（手动选用）")) { ForEach(others) { modelOption($0) } }
                    }
                } label: {
                    Text(OnboardingAnalysisChoice.displayName(settings) ?? (settings.analysisModel.isEmpty ? b("Custom", "自定义") : settings.analysisModel))
                }
                .fixedSize()
                .accessibilityLabel(b("Model", "模型"))
                .accessibilityIdentifier("analysis-model-picker")
                if let refreshModels {
                    Button(action: refreshModels) {
                        if discoveringModels {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(discoveringModels)
                    .help(b("Fetch available models from /models", "拉取可用模型列表"))
                    .accessibilityIdentifier("analysis-refresh-models")
                }
            }
    }

    private var reasoningPickerControl: some View {
        HStack(spacing: 6) {
            Text(b("Reasoning", "推理深度")).foregroundStyle(.secondary).fixedSize()
            reasoningMenu
        }
    }
    private var reasoningMenu: some View {
        let isDefault = settings.analysisThinking == .modelDefault
        return Menu {
                let modes = settings.reasoningService.availableThinkingModes(for: settings.analysisModel)
                let primary = modes.filter { recommended($0) }
                ForEach(primary) { option($0) }
                let others = modes.filter { !recommended($0) }
                if !others.isEmpty {
                    if primary.isEmpty {
                        ForEach(others) { option($0) }
                    } else {
                        Menu(b("More options", "更多档位")) { ForEach(others) { option($0) } }
                    }
                }
            } label: {
                Text(isDefault ? b("Default", "模型默认") : settings.analysisThinking.menuName)
            }
            .fixedSize()
            .disabled(isDefault)
            .accessibilityLabel(b("Reasoning", "推理深度"))
            .accessibilityIdentifier("onboarding-analysis-effort")
    }

    /// "Speed" for OpenAI, "Region" for providers with regional endpoints, nil otherwise.
    private var speedOrRegionLabel: String? {
        if settings.isOpenAIAnalysis { return b("Speed", "速度") }
        if !settings.reasoningService.regionOptions.isEmpty { return b("Region", "服务区域") }
        return nil
    }
    @ViewBuilder private var speedOrRegionControl: some View {
        if let label = speedOrRegionLabel {
            HStack(spacing: 6) {
                Text(label).foregroundStyle(.secondary).fixedSize()
                speedOrRegionMenu
            }
        }
    }
    @ViewBuilder private var speedOrRegionMenu: some View {
        if settings.isOpenAIAnalysis {
                Menu {
                    let modes = AnalysisConfigurations.processingModes(model: settings.analysisModel)
                    ForEach(modes) { processingOption($0) }
                } label: {
                    Text(settings.analysisProcessing.menuLabel)
                }
                .fixedSize()
                .disabled(!settings.supportsOpenAIFast)
                .accessibilityLabel(b("Processing mode", "处理模式"))
                .accessibilityIdentifier("onboarding-openai-processing")
        } else if !settings.reasoningService.regionOptions.isEmpty {
                Menu {
                    ForEach(settings.reasoningService.regionOptions) { region in
                        Button { settings.selectAnalysisRegion(region) } label: {
                            if settings.selectedAnalysisRegion == region {
                                Label(region.title(settings.language), systemImage: "checkmark")
                            } else {
                                Text(region.title(settings.language))
                            }
                        }
                    }
                } label: {
                    Text(settings.selectedAnalysisRegion?.title(settings.language) ?? b("Custom endpoint", "自定义端点"))
                }
                .fixedSize()
                .help(b("Keys are stored separately per region.", "各区域端点密钥独立隔离"))
                .accessibilityLabel(b("Service region", "服务区域"))
                .accessibilityIdentifier("analysis-region-picker")
        }
    }

    /// Settings: one labelled row per parameter, labels and menus in aligned columns, so long
    /// model names never push the other controls around. The accessory sits on the model row.
    private var settingsGrid: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 10) {
            if hasModelMenu {
                GridRow {
                    gridLabel(b("Model", "模型"))
                    HStack(spacing: 8) {
                        modelMenu
                        Spacer(minLength: 8)
                        if let accessory { accessory }
                    }
                }
            }
            GridRow {
                gridLabel(b("Reasoning", "推理深度"))
                HStack(spacing: 8) {
                    reasoningMenu
                    Spacer(minLength: 8)
                    if !hasModelMenu, let accessory { accessory }
                }
            }
            if let label = speedOrRegionLabel {
                GridRow {
                    gridLabel(label)
                    speedOrRegionMenu
                }
            }
        }
    }
    private func gridLabel(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).frame(width: 92, alignment: .leading)
            .gridColumnAlignment(.leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if settingsStyle {
                settingsGrid.font(.system(size: 12))
            } else {
            // Single compact row with graceful 2-row wrap so long model names never widen the page.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    modelPickerControl
                    reasoningPickerControl
                    speedOrRegionControl
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 12) {
                        modelPickerControl
                        reasoningPickerControl
                        Spacer(minLength: 0)
                    }
                    speedOrRegionControl
                }
            }.font(.system(size: 12))
            }

            if let notice = currentCatalogModel?.deprecationNotice(settings.language) {
                HStack(alignment: .center, spacing: 10) {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(LC.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let targetID = currentCatalogModel?.migrationTargetModelID,
                       let targetModel = AnalysisModelCatalog.model(targetID, service: settings.reasoningService) {
                        Button(b("Switch to \(targetModel.name)", "切换至 \(targetModel.name)")) {
                            settings.migrateDeprecatedAnalysisModel()
                        }
                        .buttonStyle(LCButtonStyle(kind: .secondary, compact: true))
                        .fixedSize()
                        .accessibilityIdentifier("migrate-deprecated-analysis-model")
                    }
                }
                .lcCallout(.warning, padding: 10)
                .accessibilityIdentifier("analysis-model-deprecation-notice")
            }

            if let discoveryError, !discoveryError.isEmpty, settings.reasoningService.supportsModelDiscovery {
                Text(discoveryError)
                    .font(.caption).foregroundStyle(LC.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            DisclosureGroup(isExpanded: $showCustomModelID) {
                VStack(alignment: .leading, spacing: 6) {
                    if settings.reasoningService == .ollama {
                        HStack(spacing: 10) {
                            Text("Base URL").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                            TextField("http://localhost:11434/v1", text: ollamaBaseURL).textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced)).frame(width: 240)
                                .accessibilityIdentifier("ollama-base-url")
                            Text(b("Local or LAN Ollama address.", "支持本机或局域网 Ollama 地址"))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                    HStack(spacing: 10) {
                        Text(settings.reasoningService == .volcengine ? b("Model / Endpoint ID", "模型 / 接入点 ID") : "API Model ID")
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                        TextField(settings.reasoningService == .volcengine ? "ep-xxxxxxxx" : "API Model ID", text: model)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced)).frame(width: 220)
                            .accessibilityIdentifier("onboarding-analysis-model")
                        Text(settings.reasoningService == .volcengine
                             ? b("Enter a model ID or Ark endpoint ID (ep-xxxxxxxx).", "可填写预设模型 ID 或方舟推理接入点 ID（ep-xxxxxxxx）")
                             : b("Route requests to an exact custom ID.", "可自定义输入，路由至指定模型"))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    if settings.analysisThinking == .modelDefault && currentCatalogModel == nil {
                        Text(b("Unknown model: optional reasoning parameters are omitted.", "未收录的模型使用模型默认，不发送额外推理参数。"))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.top, 6)
            } label: {
                Text(settings.reasoningService == .volcengine
                     ? b("Advanced: Custom Model / Ark Endpoint ID (ep-…)", "高级：自定义模型或方舟接入点 ID（ep-…）")
                     : settings.reasoningService == .ollama
                     ? b("Advanced: Ollama Server URL & Model Name", "高级：Ollama 服务地址与手动模型名")
                     : b("Advanced: Custom API Model ID", "高级：自定义 API Model ID"))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("analysis-custom-model-disclosure")
        }
        .onAppear {
            if isCustomModel || settings.reasoningService == .volcengine || settings.reasoningService == .ollama { showCustomModelID = true }
        }
        .onChange(of: settings.analysisModel) { _, _ in
            if isCustomModel { showCustomModelID = true }
        }
        .onChange(of: settings.reasoningService) { _, newValue in
            if newValue == .volcengine || newValue == .ollama { showCustomModelID = true }
        }
    }
    private func recommended(_ thinking: AnalysisThinking, processing: AnalysisProcessing? = nil) -> Bool {
        AnalysisConfigurations.recommended(model: settings.analysisModel, thinking: thinking, processing: processing ?? settings.analysisProcessing)
    }
    private func modelOption(_ item: AnalysisModel) -> some View {
        Button {
            settings.selectAnalysisModel(item.id)
            if settings.isOpenAIAnalysis {
                settings.analysisProcessing = AnalysisModelCatalog.recommendedProcessing(for: settings.reasoningService)
            }
        } label: {
            if settings.analysisModel == item.id { Label(item.menuLabel(settings.language), systemImage: "checkmark") }
            else { Text(item.menuLabel(settings.language)) }
        }
    }
    private func processingOption(_ mode: AnalysisProcessing) -> some View {
        Button { settings.analysisProcessing = mode } label: {
            if settings.analysisProcessing == mode { Label(mode.menuLabel, systemImage: "checkmark") }
            else { Text(mode.menuLabel) }
        }
    }
    private func option(_ mode: AnalysisThinking) -> some View {
        Button { settings.analysisThinking = mode } label: {
            if settings.analysisThinking == mode { Label(mode.menuName, systemImage: "checkmark") }
            else { Text(mode == .modelDefault ? b("Model default", "模型默认") : mode.menuName) }
        }
    }
}

struct OnboardingAnswerRecommendations: View {
    let language: AppLanguage
    private func b(_ en: String, _ zh: String) -> String { ServiceGuide.text(en, zh, language) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Divider()
            Text(b("Recommended starting points", "推荐你优先这样开始"))
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(Array(AnalysisConfigurations.featured.enumerated()), id: \.offset) { _, item in
                recommendation(item.service, item.title, b(item.english, item.chinese))
            }
        }.accessibilityElement(children: .combine).accessibilityIdentifier("onboarding-answer-recommendations")
    }
    private func recommendation(_ service: ReasoningService, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AnalysisProviderLogo(service: service, size: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}


/// Save the endpoint and model atomically before looking up endpoint-scoped credentials.
/// Connection templates only; credentials remain scoped to the saved endpoint.
/// Official source URLs were checked on 2026-11-18. No popularity or availability ranking.
struct CompatibleServicePreset: Identifiable {
    let id: String
    let name: String
    let baseURL: String
    let guide: String
    var path: String { "chat/completions" }
    var initialModel: String { id == "openrouter" ? "openrouter/free" : "" }
    static let all: [Self] = [
        .init(id: "siliconflow", name: "SiliconFlow / 硅基流动", baseURL: "https://api.siliconflow.cn/v1", guide: "https://api-docs.siliconflow.cn/docs/userguide/quickstart"),
        .init(id: "aihubmix", name: "AIHubMix", baseURL: "https://aihubmix.com/v1", guide: "https://aihubmix.com/playground"),
        .init(id: "302", name: "302.AI", baseURL: "https://api.302.ai/v1", guide: "https://doc-en.302.ai/5030894m0"),
        .init(id: "dmx", name: "DMXAPI (.cn)", baseURL: "https://www.dmxapi.cn/v1", guide: "https://doc.dmxapi.com/baseurl.html"),
        .init(id: "apiyi", name: "APIYI / API易", baseURL: "https://api.apiyi.com/v1", guide: "https://index.apiyi.com/quick-start"),
        .init(id: "openrouter", name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", guide: "https://openrouter.ai/docs/quickstart"),
        .init(id: "together", name: "Together AI", baseURL: "https://api.together.ai/v1", guide: "https://docs.together.ai/docs/openai-api-compatibility")
    ]
    static func matching(baseURL: String, path: String) -> Self? {
        all.first { $0.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/")) && $0.path == path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
    }
}

struct OnboardingCompatibleConnection: View {
    @ObservedObject var coordinator: AppCoordinator
    @State private var baseURL = ""
    @State private var path = ""
    @State private var model = ""
    @State private var error = ""
    @State private var presetID = "custom"
    @FocusState private var addressFocused: Bool
    private func b(_ en: String, _ zh: String) -> String { ServiceGuide.text(en, zh, coordinator.settings.language) }
    private var changed: Bool {
        baseURL != coordinator.settings.compatibleBaseURL || path != coordinator.settings.compatiblePath || model != coordinator.settings.compatibleModel
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker(b("Connection preset", "平台预设"), selection: $presetID) {
                    Text(b("Custom", "手动填写")).tag("custom")
                    ForEach(CompatibleServicePreset.all) { preset in Text(preset.name).tag(preset.id) }
                }.frame(maxWidth: 320).accessibilityIdentifier("compatible-service-preset")
                if let preset = CompatibleServicePreset.all.first(where: { $0.id == presetID }), let url = URL(string: preset.guide) {
                    Link(b("Setup & model IDs", "接入指南与模型 ID"), destination: url).font(.caption)
                }
            }
            .onChange(of: presetID) { _, id in
                guard let preset = CompatibleServicePreset.all.first(where: { $0.id == id }),
                      CompatibleServicePreset.matching(baseURL: baseURL, path: path)?.id != id else { return }
                baseURL = preset.baseURL
                path = preset.path
                model = preset.initialModel
                error = ""
            }
            Text(b("Choose a preset, enter a model ID from that platform, then save and add its API key.", "选择预设，填写该平台的模型 ID，保存后配置该平台的 API Key。"))
                .font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                GridRow {
                    Text(b("API Base URL", "API 基础地址"))
                    TextField("https://api.example.com/v1", text: $baseURL)
                        .focused($addressFocused).accessibilityIdentifier("onboarding-compatible-base")
                }
                GridRow {
                    Text(b("API path", "接口路径"))
                    TextField("chat/completions", text: $path).accessibilityIdentifier("onboarding-compatible-path")
                }
                GridRow {
                    Text("API Model ID")
                    TextField(b("Exact model ID from your provider", "服务商提供的完整模型 ID"), text: $model)
                        .accessibilityIdentifier("onboarding-analysis-model")
                }
            }.font(.system(size: 12)).textFieldStyle(.roundedBorder)
            Text(b("Base URL and path are joined. Include /v1 once. Streaming responses and Bearer API keys are required.", "基础地址与接口路径会拼接，请只填写一次 /v1。接口需支持流式回答与 Bearer API Key。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(b("Save connection", "保存连接")) { save() }
                    .disabled(!changed && !coordinator.settings.compatibleModel.isEmpty)
                    .accessibilityIdentifier("onboarding-save-compatible")
                Text(changed ? b("Save changes before testing", "保存修改后再测试") :
                    coordinator.settings.compatibleBaseURL.isEmpty ? b("Enter your service address first", "请先填写服务地址") :
                    b("Saved · configure the API key below", "已保存 · 可在下方配置 API Key"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(LC.danger).fixedSize(horizontal: false, vertical: true) }
        }.onAppear {
            baseURL = coordinator.settings.compatibleBaseURL
            path = coordinator.settings.compatiblePath
            model = coordinator.settings.compatibleModel
            presetID = CompatibleServicePreset.matching(baseURL: baseURL, path: path)?.id ?? "custom"
        }.onReceive(NotificationCenter.default.publisher(for: .onboardingFocusCredential)) { _ in
            if (try? coordinator.settings.compatibleEndpoint()) == nil { addressFocused = true }
        }
    }
    private func save() {
        do {
            _ = try ServiceEndpoint.make(baseURL: baseURL, path: path)
            guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CopilotError.message("Enter an analysis model name in Services.")
            }
            var settings = coordinator.settings
            baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            path = path.trimmingCharacters(in: .whitespacesAndNewlines)
            model = model.trimmingCharacters(in: .whitespacesAndNewlines)
            settings.compatibleBaseURL = baseURL
            settings.compatiblePath = path
            settings.compatibleModel = model
            coordinator.settings = settings
            error = ""
        } catch { self.error = L10n.text(error.localizedDescription, language: coordinator.settings.language) }
    }
}
