import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct LocalModelCard: View {
    var compact = false
    @State private var confirmRemoval = false
    @ObservedObject var manager: LocalModelManager
    let kind: LocalModelKind
    let language: AppLanguage
    let locked: Bool
    let remove: () -> Void
    private func t(_ text: String) -> String { L10n.text(text, language: language) }
    private var title: String {
        kind == .embedding ? ServiceGuide.text("\(LocalModelKind.embeddingName) local index model", "\(LocalModelKind.embeddingName) 本地索引模型", language) : kind.title
    }
    /// Bundled models ship inside the app; only downloadable ones show a download size.
    private var sizeLabel: String {
        kind.isBundled ? ServiceGuide.text("Built into the app", "已随应用内置", language) + " · " + kind.downloadSize
                       : t("Download size") + " · " + kind.downloadSize
    }
    private var statusLabel: some View {
        Label(statusTitle, systemImage: manager.health[kind]?.ready == true ? "checkmark.circle.fill"
              : manager.queued.contains(kind) ? "clock" : "arrow.down.circle")
            .font(.caption).foregroundStyle(manager.health[kind]?.ready == true ? LC.success : Color.secondary)
    }
    /// Compact sits inside another settings card; otherwise it is a settings card of its own.
    var body: some View {
        Group {
            if compact {
                details
            } else {
                LCSettingsCard(title, subtitle: sizeLabel, systemImage: "cpu", tone: .success) {
                    details
                } accessory: { statusLabel }
            }
        }
        .onAppear { manager.refresh() }
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            if compact {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).font(.headline)
                        Text(sizeLabel).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    statusLabel
                }
            }
            if !kind.isBundled {
                Text(ServiceGuide.text("Automatically tries available download sources. Progress is for the current file.", "自动尝试可用下载线路；进度显示当前文件的下载比例。", language))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if manager.downloading == kind {
                if let value = manager.downloadProgress {
                    ProgressView(value: value)
                    Text("\(Int(value * 100))% · " + manager.transferStatus).font(.caption.monospacedDigit())
                } else { ProgressView().progressViewStyle(.linear); Text(manager.transferStatus).font(.caption) }
                HStack { ProgressView().controlSize(.small); Text(t(manager.message)).font(.caption); Spacer(); Button(t("Cancel")) { manager.cancel() } }
            } else if manager.queued.contains(kind) {
                Text(ServiceGuide.text("Download is queued and will start automatically after the current model.", "已加入下载队列，当前模型完成后会自动开始。", language))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    if !kind.isBundled {
                    Button(t(manager.installed.contains(kind) ? "Download again" : "Download model")) { manager.install(kind) }
                        .disabled(locked || manager.downloading != nil).accessibilityIdentifier("download-" + kind.rawValue)
                    }
                    if manager.installed.contains(kind) {
                        Button(ServiceGuide.text("Run self-check", "运行自检", language)) { manager.runSelfCheck(kind) }
                            .disabled(locked || manager.downloading != nil).accessibilityIdentifier("selfcheck-" + kind.rawValue)
                        if !kind.isBundled {
                        Button(ServiceGuide.text("Delete local model…", "删除本地模型…", language), role: .destructive) { confirmRemoval = true }
                            .foregroundStyle(LC.danger)
                            .disabled(locked || manager.downloading != nil)
                            .confirmationDialog(ServiceGuide.text("Delete this local model?", "删除此本地模型？", language), isPresented: $confirmRemoval) {
                                Button(ServiceGuide.text("Delete", "删除", language), role: .destructive, action: remove)
                            } message: { Text(ServiceGuide.text("Download again to use it. Knowledge documents, indexes and settings are retained.", "下次使用需要重新下载。知识库文档、索引和设置均保留。", language)) }
                        }
                    }
                }
                if manager.downloading == nil, manager.messageKind == kind, !manager.message.isEmpty { Text(t(manager.message)).font(.caption).foregroundStyle(.secondary) }
            }
            if let report = manager.health[kind] {
                Text(language.interfaceText(report.advice(english: !language.usesChinese)))
                    .font(.caption).foregroundStyle(report.ready ? Color.secondary : LC.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("selfcheck-result-" + kind.rawValue)
            }
        }
    }
    private var statusTitle: String {
        if manager.checking == kind { return ServiceGuide.text("Checking…", "正在自检…", language) }
        if let report = manager.health[kind] {
            if kind == .embedding && report.ready { return ServiceGuide.text("Self-check passed · offline indexing ready", "自检通过，可离线用于知识库索引", language) }
            return report.ready ? (ServiceGuide.text("Self-check passed · offline ready", "自检通过 · 可离线使用", language)) : (ServiceGuide.text("Self-check failed", "自检未通过", language))
        }
        if manager.downloading == kind { return ServiceGuide.text("Downloading…", "正在下载…", language) }
        if manager.installed.contains(kind) { return ServiceGuide.text("Downloaded · not checked", "已下载 · 尚未自检", language) }
        if manager.queued.contains(kind) { return ServiceGuide.text("Queued for download", "等待下载", language) }
        if manager.failures[kind] != nil { return ServiceGuide.text("Download failed", "下载失败", language) }
        return t("Not downloaded")
    }
}

struct CredentialStatus: View {
    @ObservedObject var coordinator: AppCoordinator
    let analysis: Bool
    var embedding = false
    /// Title and masked key only, for a row that also holds the key's buttons.
    var compact = false
    private var available: Bool { analysis ? coordinator.hasAnalysisKey : embedding ? coordinator.hasIndexKey : coordinator.hasAPIKey }
    private var checking: Bool { analysis ? coordinator.isCheckingAnalysisKey : embedding ? coordinator.isCheckingIndexKey : coordinator.isCheckingKey }
    private var needsAuthorization: Bool { analysis ? coordinator.analysisKeyNeedsAuthorization : embedding ? coordinator.indexKeyNeedsAuthorization : coordinator.keyNeedsAuthorization }
    private func t(_ value: String) -> String { L10n.text(value, language: coordinator.settings.language) }
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: available ? "checkmark.shield.fill" : "key.horizontal")
                .font(.title2).foregroundStyle((embedding ? coordinator.embeddingVerification.isReady : available) ? LC.success : .secondary)
            VStack(alignment: .leading, spacing: 5) {
                Text(t(embedding ? (coordinator.embeddingVerification.isReady ? "Verified · ready" : available ? "API key saved · verification required" : "API key not configured") : coordinator.isMock ? "Mock credential" : checking ? "Checking Keychain…" : available ? "API key configured" : needsAuthorization ? "API key saved · authorization needed" : "API key not configured")).font(.headline)
                if available && !coordinator.isMock {
                    Text("••••••••").font(.system(.body, design: .monospaced)).accessibilityLabel(t("Key hidden"))
                    if !compact {
                        Text(t(embedding && !coordinator.embeddingVerification.isReady ? "Key saved. Service verification is still required." : "Credential ready. Its contents are never displayed here.")).font(.caption).foregroundStyle(.secondary)
                    }
                } else if compact && available {
                    EmptyView()
                } else {
                    Text(t(analysis ? coordinator.analysisKeyStatus : embedding ? coordinator.indexKeyStatus : coordinator.keyStatus)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer()
            if checking { ProgressView().controlSize(.small) }
        }.accessibilityElement(children: .contain)
    }
}

extension Notification.Name {
    static let onboardingFocusCredential = Notification.Name("livecopilot.onboarding.focusCredential")
}

struct CredentialEditor: View {
    @FocusState private var credentialFocused: Bool

    @ObservedObject var coordinator: AppCoordinator
    let analysis: Bool
    var onboarding = false
    var liveLayout = false
    var embeddingLayout = false
    var analysisLayout = false
    private var hasConnectionTest: Bool { liveLayout || embeddingLayout || analysisLayout }
    @State private var editing = false
    @State private var value = ""
    @State private var message = ""
    @State private var saving = false
    @State private var confirmingRemoval = false
    @State private var showKeyCheck = false
    @State private var editorVisible = false
    @State private var testingConnection = false
    @State private var connectionTestMessage = ""
    @State private var connectionTestSucceeded = false
    @State private var connectionTestTask: Task<Void, Never>?
    @State private var connectionTestID = UUID()
    @State private var testedCredentialRevision: UUID?
    @State private var connectionFailure: OnboardingConnectionFailure?
    private var effectiveFailure: OnboardingConnectionFailure? {
        if analysisLayout { return coordinator.analysisConnectionFailure }
        if embeddingLayout, case .failed(let message) = coordinator.embeddingVerification {
            return .classify(CopilotError.message(message))
        }
        return connectionFailure
    }
    private var connectionVerified: Bool {
        if analysisLayout { return coordinator.isAnalysisConnectionVerified }
        if embeddingLayout { return coordinator.embeddingVerification.isReady }
        return connectionTestSucceeded
    }
    private var connectionBusy: Bool { testingConnection || (analysisLayout && coordinator.testingAnalysisConnection) || (embeddingLayout && coordinator.embeddingVerification.isChecking) }
    private var analysisConnectionIdentity: String {
        let s = coordinator.settings
        return [s.reasoningService.rawValue, s.analysisModel, s.reasoningEffort, s.analysisProcessing.rawValue,
                s.anthropicEffort, s.deepSeekEffort, s.presetConnection?.thinking.rawValue ?? "",
                (try? s.analysisCredentialReference().account) ?? "invalid"].joined(separator: "|")
    }
    /// Which OpenAI place this editor configures (answers when `analysis`, otherwise speech or indexing).
    private var place: OpenAIKeySlot { analysis ? .answers : embeddingLayout ? .index : .speech }
    private var isOpenAIPlace: Bool { analysis ? coordinator.settings.isOpenAIAnalysis : true }
    /// The slot this place reads; another place's slot when it syncs that key.
    private var keySource: OpenAIKeySlot { coordinator.settings.openAIKeySource(for: place) }
    private var synced: Bool { isOpenAIPlace && keySource != place }
    private var available: Bool {
        analysis ? coordinator.hasAnalysisKey : place == .index ? coordinator.hasIndexKey : coordinator.hasAPIKey
    }
    private var checking: Bool {
        analysis ? coordinator.isCheckingAnalysisKey : place == .index ? coordinator.isCheckingIndexKey : coordinator.isCheckingKey
    }
    private var needsAuthorization: Bool {
        analysis ? coordinator.analysisKeyNeedsAuthorization : place == .index ? coordinator.indexKeyNeedsAuthorization : coordinator.keyNeedsAuthorization
    }
    private var credentialIdentity: String {
        analysis ? ((try? coordinator.settings.analysisCredentialReference()).map(CredentialVault.account) ?? coordinator.settings.reasoningService.rawValue)
                 : place.rawValue + "|" + keySource.rawValue
    }
    private var checkFeedback: CredentialCheckFeedback? {
        analysis ? coordinator.analysisKeyCheckFeedback : place == .index ? coordinator.indexKeyCheckFeedback : coordinator.liveKeyCheckFeedback
    }
    private func refreshKey(interactive: Bool) {
        if analysis { _ = coordinator.refreshAnalysisKeyState(interactive: interactive) }
        else if place == .index { _ = coordinator.refreshIndexKeyState(interactive: interactive) }
        else { _ = coordinator.refreshKeyState(interactive: interactive) }
    }
    private var requiresKey: Bool { !analysisLayout || coordinator.settings.reasoningService.requiresAPIKey }
    private var analysisCardStatus: (text: String, tone: LC.Tone)? {
        guard analysisLayout || embeddingLayout else { return nil }
        let lang = coordinator.settings.language
        if connectionBusy { return (ServiceGuide.text("Testing…", "测试中…", lang), .accent) }
        if effectiveFailure != nil { return (ServiceGuide.text("Connection failed", "连接失败", lang), .warning) }
        if connectionVerified { return (ServiceGuide.text("Verified", "已验证", lang), .success) }
        if !requiresKey { return (ServiceGuide.text("No key needed", "免密钥", lang), .success) }
        if synced && available { return (ServiceGuide.text("Synced", "已同步", lang), .neutral) }
        if available { return (ServiceGuide.text("Saved", "已保存", lang), .neutral) }
        return (ServiceGuide.text("Not configured", "未配置", lang), .warning)
    }
    private func t(_ text: String) -> String { L10n.text(text, language: coordinator.settings.language) }
    var body: some View {
        Group {
            if liveLayout { fields }
            else if onboarding { fields }
            else {
                LCSettingsCard(analysisLayout
                               ? (!requiresKey
                                  ? ServiceGuide.text("Local connection & optional API Key", "本地连接测试（API Key 可选）", coordinator.settings.language)
                                  : ServiceGuide.text("API Key & connection test", "API Key 与连接测试", coordinator.settings.language))
                               : embeddingLayout ? ServiceGuide.text("API Key & connection test", "API Key 与连接测试", coordinator.settings.language)
                               : "API Key",
                               systemImage: requiresKey ? "key" : "desktopcomputer", tone: requiresKey ? .warning : .accent, status: analysisCardStatus) {
                    fields
                }
            }
        }
        .confirmationDialog(t("Remove this service's saved key?"), isPresented: $confirmingRemoval) {
            Button(t("Remove"), role: .destructive) {
                Task {
                    resetConnectionTest(); saving = true; showKeyCheck = false; coordinator.clearCredentialCheckFeedback(analysis: analysis, place: place); defer { saving = false }
                    do { try await coordinator.removeCredential(analysis: analysis, place: place); message = "Saved key removed." }
                    catch { message = error.localizedDescription }
                }
            }
            Button(t("Cancel"), role: .cancel) {}
        } message: {
            let others = isOpenAIPlace ? coordinator.placesSyncing(from: keySource, excluding: place) : []
            if !others.isEmpty {
                let names = others.map { "「" + $0.title(coordinator.settings.language) + "」" }.joined(separator: "、")
                Text(ServiceGuide.text("\(others.map { $0.title(.english) }.joined(separator: " and ")) also use this key and will stop working until they have one.",
                                       "\(names)也在同步此密钥，移除后它们将无法使用，直到重新配置。", coordinator.settings.language))
            }
        }
        .onAppear { editorVisible = true }
        .onDisappear { editorVisible = false; value = ""; editing = false; resetConnectionTest() }
        .onReceive(NotificationCenter.default.publisher(for: .onboardingFocusCredential)) { _ in
            guard onboarding else { return }
            editing = true
            credentialFocused = true
        }
        .onChange(of: coordinator.settings.liveModel) { _, _ in if liveLayout { resetConnectionTest() } }
        .onChange(of: coordinator.settings.embeddingModel) { _, _ in if embeddingLayout { resetConnectionTest() } }
        .onChange(of: available) { _, newValue in if !newValue { resetConnectionTest() } }
        .onChange(of: analysisConnectionIdentity) { _, _ in if analysisLayout { resetConnectionTest() } }
        .onChange(of: coordinator.answerCredentialRevision) { _, revision in if revision != testedCredentialRevision { resetConnectionTest() } }
        .onChange(of: credentialIdentity) { _, _ in resetConnectionTest(); showKeyCheck = false; coordinator.clearCredentialCheckFeedback(analysis: analysis, place: place); message = ""; value = ""; editing = false }
    }
    private var fields: some View {
            VStack(alignment: .leading, spacing: onboarding ? 10 : 14) {
                if isOpenAIPlace { keySourcePicker }
                if synced {
                    syncedRow
                } else if !onboarding && statusBesideButtons {
                    // Status on the left, actions on the right; the actions drop below as a group
                    // when the card is too narrow, instead of the row breaking apart.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 16) {
                            CredentialStatus(coordinator: coordinator, analysis: analysis, embedding: embeddingLayout)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 10) { actionButtons }
                                .buttonStyle(.bordered).lineLimit(1).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 14) {
                            CredentialStatus(coordinator: coordinator, analysis: analysis, embedding: embeddingLayout)
                            HStack(spacing: 10) { actionButtons }
                                .buttonStyle(.bordered).lineLimit(1).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else if !onboarding {
                    // No key yet, or replacing one: the field and its Save sit on one row.
                    CredentialStatus(coordinator: coordinator, analysis: analysis, embedding: embeddingLayout, compact: available)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 10) {
                            keyField.frame(minWidth: 240)
                            HStack(spacing: 10) { actionButtons }
                                .buttonStyle(.bordered).lineLimit(1).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            keyField
                            HStack(spacing: 10) { actionButtons }
                                .buttonStyle(.bordered).lineLimit(1).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if synced {
                    EmptyView()
                } else if onboarding {
                    if editing || (!available && !needsAuthorization) {
                        HStack(alignment: .center, spacing: 10) {
                            SecureField(t(available ? "Enter a replacement key" : "Enter a key to save in Keychain"), text: $value)
                                .textFieldStyle(.roundedBorder).focused($credentialFocused).frame(minWidth: 200)
                                .accessibilityIdentifier("credential-input")
                            HStack(spacing: 10) { actionButtons }.lineLimit(1).fixedSize()
                        }
                        .buttonStyle(.bordered).fixedSize(horizontal: false, vertical: true)
                    } else {
                        // Two clean rows once configured so "API Key 已配置" never wraps into narrow columns
                        // and action buttons + Remove never clip off the right edge.
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .center, spacing: 10) {
                                CredentialStatus(coordinator: coordinator, analysis: analysis, embedding: embeddingLayout, compact: true)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                if hasConnectionTest && !connectionBusy && (connectionVerified || effectiveFailure != nil) {
                                    OnboardingConnectionFeedback(language: coordinator.settings.language, testing: false,
                                        verified: connectionVerified, saved: available, mock: coordinator.isMock,
                                        failure: effectiveFailure, compact: true)
                                        .lineLimit(1).fixedSize()
                                        .help(effectiveFailure?.detail(coordinator.settings.language) ?? t(connectionTestMessage))
                                }
                            }
                            HStack(spacing: 10) { actionButtons(showInlineFeedback: false) }
                                .buttonStyle(.bordered)
                                .lineLimit(1)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if hasConnectionTest, let failure = effectiveFailure, !connectionBusy {
                    if onboarding {
                        Text(failure.detail(coordinator.settings.language)).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .accessibilityIdentifier("credential-connection-failure-detail")
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(failure.title(coordinator.settings.language), systemImage: "exclamationmark.triangle.fill")
                                .font(.callout.weight(.semibold)).foregroundStyle(LC.warning)
                            Text(failure.detail(coordinator.settings.language))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                .accessibilityIdentifier("credential-connection-failure-detail")
                        }
                        .lcCallout(.warning, padding: 12)
                        .accessibilityIdentifier("credential-connection-failure-callout")
                    }
                }
                if !onboarding && analysisLayout && !available && !needsAuthorization {
                    Text(!requiresKey
                         ? ServiceGuide.text("Local Ollama requires no API key (a placeholder token is sent automatically). Click Test connection to check local reachability and fetch downloaded models.",
                                             "本地 Ollama 无需 API Key（留空将自动使用占位凭证）。点击「测试连接」可检测本地服务并自动拉取已下载模型。",
                                             coordinator.settings.language)
                         : ServiceGuide.text("Save this provider's API key to test the connection and generate answers.", "保存当前服务商的 API Key 后即可测试连接并生成回答。", coordinator.settings.language))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let checkFeedback, !connectionVerified {
                    Label(checkFeedback.message(coordinator.settings.language), systemImage: checkFeedback.symbol)
                        .font(.caption).foregroundStyle(checkFeedback == .found ? LC.success : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("credential-check-result")
                }
                if !message.isEmpty { Text(t(message)).font(.caption).textSelection(.enabled) }
                if onboarding {
                    Text(ServiceGuide.text("Check key confirms the saved key is accessible in this Mac’s Keychain.", "检查密钥会确认本机钥匙串中的密钥能否读取；", coordinator.settings.language)
                         + (analysisLayout ? (coordinator.settings.language.usesChinese ? "" : " ") + ServiceGuide.text("Testing sends one short example question, without your conversation or documents, and may incur API charges.", "测试仅发送一条简短示例问题，不附带对话或资料，可能产生 API 费用。", coordinator.settings.language) : ""))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    // One wording for every key card: where the key lives, how OpenAI keys sync,
                    // and (where a test exists) what testing sends.
                    let lang = coordinator.settings.language
                    let storage = isOpenAIPlace
                        ? ServiceGuide.text("Saved only in this Mac's Keychain. An OpenAI key saved in one place can be synced by the others without copying it.",
                                            "密钥仅保存在本机 macOS 钥匙串；任一处保存的 OpenAI 密钥，其他两处可直接同步使用，不会复制。", lang)
                        : ServiceGuide.text("Saved only in this Mac's Keychain, separately for each provider.", "密钥仅保存在本机 macOS 钥匙串，各服务商独立保存。", lang)
                    let test = analysisLayout
                        ? ServiceGuide.text(" Testing sends one short example question, without your conversation or documents, and may incur API charges.",
                                            "测试仅发送一条简短示例问题，不附带对话或资料，可能产生少量 API 费用。", lang)
                        : ""
                    Text(storage + test)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
    }
    /// Settings with a saved key and nothing being typed: one status + actions row.
    private var statusBesideButtons: Bool {
        !onboarding && !editing && (available || needsAuthorization)
    }
    private var keyField: some View {
        SecureField(t(available ? "Enter a replacement key" : "Enter a key to save in Keychain"), text: $value)
            .textFieldStyle(.roundedBorder).focused($credentialFocused)
            .onSubmit { if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { save() } }
            .accessibilityIdentifier("credential-input")
    }
    /// Each OpenAI place keeps its own key or reads another place's ("sync from"). Places that
    /// have no key yet are listed but disabled, so the choice is visible before it is possible.
    private var keySourcePicker: some View {
        let lang = coordinator.settings.language
        let others = OpenAIKeySlot.allCases.filter { $0 != place }
        return HStack(alignment: .center, spacing: 10) {
            Text(ServiceGuide.text("Key source", "密钥来源", lang)).foregroundStyle(.secondary).fixedSize()
            Menu {
                Button { coordinator.settings.setOpenAIKeySource(place, for: place) } label: {
                    if keySource == place { Label(ServiceGuide.text("Own key", "单独密钥", lang), systemImage: "checkmark") }
                    else { Text(ServiceGuide.text("Own key", "单独密钥", lang)) }
                }
                Section(ServiceGuide.text("Sync an OpenAI key saved elsewhere", "同步已在别处保存的 OpenAI 密钥", lang)) {
                    ForEach(others) { slot in
                        let saved = coordinator.savedOpenAIKeySlots.contains(slot)
                        Button { coordinator.settings.setOpenAIKeySource(slot, for: place) } label: {
                            let title = ServiceGuide.text("From ", "同步自「", lang) + slot.title(lang) + ServiceGuide.text("", "」", lang)
                                + (saved ? "" : ServiceGuide.text(" · no key yet", " · 尚未保存", lang))
                            if keySource == slot { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                        .disabled(!saved && keySource != slot)
                    }
                }
            } label: {
                Label(keySource == place ? ServiceGuide.text("Own key", "单独密钥", lang)
                                         : ServiceGuide.text("From ", "同步自「", lang) + keySource.title(lang) + ServiceGuide.text("", "」", lang),
                      systemImage: keySource == place ? "key" : "link")
            }
            .fixedSize()
            .disabled(connectionBusy || saving)
            .accessibilityIdentifier(analysis ? "analysis-share-openai-key" : "openai-key-source-" + place.rawValue)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
    }
    /// A place that syncs another place's key shows where it comes from; the key itself is managed
    /// (replaced, removed) only where it is saved.
    private var syncedRow: some View {
        let lang = coordinator.settings.language
        let source = "「" + keySource.title(lang) + "」"
        let sourceEN = keySource.title(.english)
        let status = VStack(alignment: .leading, spacing: 3) {
            Text(available ? ServiceGuide.text("Using the key saved in \(sourceEN)", "正在使用\(source)中保存的密钥", lang)
                 : needsAuthorization ? ServiceGuide.text("\(sourceEN)'s key needs authorization", "\(source)的密钥需要授权", lang)
                 : ServiceGuide.text("\(sourceEN) has no key saved", "\(source)尚未保存密钥", lang))
                .font(.headline)
            Text(available ? ServiceGuide.text("Replace or remove it there; changes apply here at once.", "在那里更换或移除，此处随之更新。", lang)
                 : ServiceGuide.text("Save a key there, or choose Own key above.", "请先在那里保存密钥，或在上方改用单独密钥。", lang))
                .font(.caption).foregroundStyle(.secondary)
        }
        let icon = Image(systemName: available ? "link.circle.fill" : "exclamationmark.circle")
            .font(.title2).foregroundStyle(available ? LC.success : LC.warning)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                icon; status.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 16)
                HStack(spacing: 10) { actionButtons }.buttonStyle(.bordered).lineLimit(1).fixedSize()
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) { icon; status }
                HStack(spacing: 10) { actionButtons }.buttonStyle(.bordered).lineLimit(1).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("openai-key-synced")
    }
    @ViewBuilder private var actionButtons: some View { actionButtons(showInlineFeedback: true) }
    @ViewBuilder private func actionButtons(showInlineFeedback: Bool) -> some View {
                    if synced {
                        EmptyView()
                    } else if editing || (!available && !needsAuthorization) {
                        Button(liveLayout || embeddingLayout ? ServiceGuide.text("Save and verify", "保存并验证", coordinator.settings.language) : ServiceGuide.text("Save to Keychain", "保存到钥匙串", coordinator.settings.language)) { save() }
                            .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving || checking || connectionBusy || coordinator.isMock)
                        if available || needsAuthorization { Button(t("Cancel")) { editing = false; value = "" } }
                    } else if available || needsAuthorization {
                        Button(t("Replace key…")) { editing = true; message = "" }
                            .disabled(coordinator.isMock || connectionBusy)
                    }
                    Button(t(needsAuthorization ? "Authorize saved key" : "Check key")) {
                        showKeyCheck = true; message = ""
                        refreshKey(interactive: true)
                    }.disabled(checking || saving || connectionBusy).accessibilityIdentifier("credential-check-saved")
                    .popover(isPresented: $showKeyCheck, arrowEdge: .top) {
                        CredentialCheckResultView(feedback: checkFeedback ?? .checking, language: coordinator.settings.language) {
                            showKeyCheck = false
                        }
                    }
                    if hasConnectionTest {
                        Button(ServiceGuide.text(effectiveFailure == nil ? "Test connection" : "Retry test", effectiveFailure == nil ? "测试连接" : "重新测试", coordinator.settings.language)) { testConnection() }
                            .buttonStyle(.borderedProminent).tint(LC.accent)
                            .disabled((requiresKey && !available) || saving || checking || connectionBusy || coordinator.isRunning || coordinator.isTransitioning || (analysisLayout && requiresKey && coordinator.settings.analysisModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || (coordinator.isMock && !analysisLayout))
                            .accessibilityIdentifier(onboarding ? "onboarding-test-connection" : "credential-test-connection")
                        if connectionBusy {
                            ProgressView().controlSize(.small)
                            if testingConnection { Button(t("Cancel")) { resetConnectionTest() } }
                        }
                        if showInlineFeedback && !connectionBusy && (connectionVerified || (onboarding && effectiveFailure != nil)) {
                            OnboardingConnectionFeedback(language: coordinator.settings.language, testing: false,
                                verified: connectionVerified, saved: available, mock: coordinator.isMock,
                                failure: effectiveFailure, compact: true)
                                .lineLimit(1).layoutPriority(-1)
                                .help(effectiveFailure?.detail(coordinator.settings.language) ?? t(connectionTestMessage))
                        }
                    }
                    Spacer(minLength: 0)
                    if !synced && (available || needsAuthorization) { Button(t("Remove"), role: .destructive) { confirmingRemoval = true }.disabled(saving || checking || connectionBusy || coordinator.isMock) }
                    }
    private func resetConnectionTest() {
        connectionTestID = UUID(); connectionTestTask?.cancel(); connectionTestTask = nil
        testingConnection = false; connectionTestMessage = ""; connectionTestSucceeded = false; connectionFailure = nil
    }
    private func testConnection() {
        resetConnectionTest()
        testingConnection = true; connectionTestMessage = embeddingLayout ? "Connecting to the embedding service…" : "Connecting to the speech service…"
        let id = connectionTestID
        testedCredentialRevision = coordinator.answerCredentialRevision
        connectionTestTask = Task { @MainActor in
            do {
                if analysisLayout { try await coordinator.testAnalysisConnection() }
                else if embeddingLayout { try await coordinator.testEmbeddingConnection() }
                else { try await coordinator.testLiveConnection() }
                guard !Task.isCancelled, id == connectionTestID else { return }
                connectionTestSucceeded = true; connectionTestMessage = embeddingLayout ? "Embedding service connection successful." : "Speech service connection successful."
            } catch {
                guard !Task.isCancelled, id == connectionTestID else { return }
                connectionTestSucceeded = false; connectionTestMessage = error.localizedDescription; connectionFailure = .classify(error)
            }
            testingConnection = false
        }
    }
    private func save() {
        resetConnectionTest()
        let key = value; value = ""; saving = true; showKeyCheck = false; coordinator.clearCredentialCheckFeedback(analysis: analysis, place: place)
        Task {
            defer { saving = false }
            do { try await coordinator.saveCredential(key, analysis: analysis, place: place); editing = false; message = "Saved in macOS Keychain."
                if liveLayout && editorVisible { testConnection() }
            }
            catch { message = error.localizedDescription }
        }
    }
}

/// Explicit view grouping keeps section labels and controls accessible independently.
struct SettingsSection<Content: View, Heading: View>: View {
    let content: Content
    let heading: Heading
    init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Heading) {
        self.content = content(); self.heading = label()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading.font(LC.Typo.callout.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            content.frame(maxWidth: .infinity, alignment: .leading)
                .lcSurface()
        }.accessibilityElement(children: .contain)
    }
}

/// Anchored to the initiating button so results remain visible even in a scrolled card.
struct CredentialCheckResultView: View {
    let feedback: CredentialCheckFeedback
    let language: AppLanguage
    let dismiss: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if feedback == .checking { ProgressView().controlSize(.small) }
                else { Image(systemName: feedback.symbol).foregroundStyle(feedback == .found ? LC.success : LC.accent) }
                Text(feedback.title(language)).font(.headline)
            }
            Text(feedback.message(language)).font(.system(size: 12))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button(ServiceGuide.text("Done", "知道了", language), action: dismiss) }
        }.padding(18).frame(width: 290, alignment: .leading)
            .accessibilityIdentifier("credential-check-popover")
    }
}

/// Presentation-only presets; persisted thresholds and the inference policy stay unchanged.
