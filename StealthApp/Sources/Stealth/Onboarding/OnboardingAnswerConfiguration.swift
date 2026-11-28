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
        VStack(alignment: .leading, spacing: settingsStyle ? 12 : 10) {
            providerRow
            Text(AnalysisModelCatalog.description(for: settings.reasoningService, language: settings.language))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("analysis-provider-description")
            if settings.reasoningService == .compatible {
                Divider()
                OnboardingCompatibleConnection(coordinator: coordinator)
            } else {
                Divider()
                AnalysisModelFields(settings: $coordinator.settings, settingsStyle: settingsStyle)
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
            if settings.isOpenAIAnalysis {
                Toggle(b("Use speech OpenAI key", "与语音识别共用 OpenAI 密钥"), isOn: Binding(
                    get: { coordinator.hasAPIKey && settings.reasoningService == .sharedOpenAI },
                    set: { coordinator.settings.selectAnalysisService($0 && coordinator.hasAPIKey ? .sharedOpenAI : .separateOpenAI) }))
                    .disabled(!coordinator.hasAPIKey)
                    .toggleStyle(.checkbox).font(.system(size: 11))
                    .fixedSize()
                    .accessibilityIdentifier("analysis-share-openai-key")
            }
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

/// Grouped provider picker with brand logos so 7 providers scan cleanly without crowding 860 pt widths.
private struct AnalysisProviderMenu: View {
    let selected: ReasoningService
    let language: AppLanguage
    let select: (ReasoningService) -> Void

    private func b(_ en: String, _ zh: String) -> String { ServiceGuide.text(en, zh, language) }
    private func title(for service: ReasoningService) -> String {
        switch service {
        case .sharedOpenAI, .separateOpenAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .deepSeek: return "DeepSeek"
        case .qwen: return "Qwen"
        case .glm: return "GLM · Zhipu"
        case .kimi: return "Kimi · Moonshot"
        case .compatible: return b("Custom compatible API", "自定义兼容接口")
        }
    }

    var body: some View {
        Menu {
            item(.separateOpenAI)
            item(.anthropic)
            item(.deepSeek)
            item(.qwen)
            item(.glm)
            item(.kimi)
            Divider()
            item(.compatible)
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
    private func compactPill(_ title: String, disabled: Bool = false) -> some View {
        HStack(spacing: 5) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(disabled ? .secondary : .primary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: LC.Radius.control, style: .continuous))
    }

    @ViewBuilder private var modelPickerControl: some View {
        if !knownModels.isEmpty {
            HStack(spacing: 6) {
                Text(b("Model", "模型")).foregroundStyle(.secondary).fixedSize()
                Menu {
                    let recommendedModels = knownModels.filter { AnalysisConfigurations.modelIsRecommended($0.id) }
                    ForEach(recommendedModels) { modelOption($0) }
                    let others = knownModels.filter { !AnalysisConfigurations.modelIsRecommended($0.id) }
                    if !others.isEmpty {
                        Menu(b("More models (manual)", "更多模型（手动选用）")) { ForEach(others) { modelOption($0) } }
                    }
                } label: {
                    compactPill(OnboardingAnalysisChoice.displayName(settings) ?? b("Custom", "自定义"))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(b("Model", "模型"))
                .accessibilityIdentifier("analysis-model-picker")
            }
        }
    }

    private var reasoningPickerControl: some View {
        let isDefault = settings.analysisThinking == .modelDefault
        return HStack(spacing: 6) {
            Text(b("Reasoning", "推理深度")).foregroundStyle(.secondary).fixedSize()
            Menu {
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
                compactPill(isDefault ? b("Default", "模型默认") : settings.analysisThinking.menuName, disabled: isDefault)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(isDefault)
            .accessibilityLabel(b("Reasoning", "推理深度"))
            .accessibilityIdentifier("onboarding-analysis-effort")
        }
    }

    @ViewBuilder private var speedOrRegionControl: some View {
        if settings.isOpenAIAnalysis {
            let disabled = !settings.supportsOpenAIFast
            HStack(spacing: 6) {
                Text(b("Speed", "速度")).foregroundStyle(.secondary).fixedSize()
                Menu {
                    let modes = AnalysisConfigurations.processingModes(model: settings.analysisModel)
                    ForEach(modes) { processingOption($0) }
                } label: {
                    compactPill(settings.analysisProcessing.menuLabel, disabled: disabled)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(disabled)
                .accessibilityLabel(b("Processing mode", "处理模式"))
                .accessibilityIdentifier("onboarding-openai-processing")
            }
        } else if !settings.reasoningService.regionOptions.isEmpty {
            HStack(spacing: 6) {
                Text(b("Region", "服务区域")).foregroundStyle(.secondary).fixedSize()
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
                    compactPill(settings.selectedAnalysisRegion?.title(settings.language) ?? b("Custom endpoint", "自定义端点"))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(b("Keys are stored separately per region.", "各区域端点密钥独立隔离"))
                .accessibilityLabel(b("Service region", "服务区域"))
                .accessibilityIdentifier("analysis-region-picker")
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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

            DisclosureGroup(isExpanded: $showCustomModelID) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text("API Model ID").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                        TextField("API Model ID", text: model).textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced)).frame(width: 210)
                            .accessibilityIdentifier("onboarding-analysis-model")
                        Text(b("Route requests to an exact custom ID.", "可自定义输入，路由至指定模型"))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    if settings.analysisThinking == .modelDefault {
                        Text(b("Unknown model: optional reasoning parameters are omitted.", "未收录的模型使用模型默认，不发送额外推理参数。"))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.top, 6)
            } label: {
                Text(b("Advanced: Custom API Model ID", "高级：自定义 API Model ID"))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("analysis-custom-model-disclosure")
        }
        .onAppear {
            if isCustomModel { showCustomModelID = true }
        }
        .onChange(of: settings.analysisModel) { _, _ in
            if isCustomModel { showCustomModelID = true }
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
