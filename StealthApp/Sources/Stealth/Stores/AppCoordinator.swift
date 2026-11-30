import Foundation
import Combine

@MainActor
final class AppCoordinator: ObservableObject {
    let transcript = TranscriptStore()
    let translation = TranscriptTranslationStore()
    let levels = AudioLevelStore()
    private var translationCredentialReference: CredentialReference?
    /// Test-only factory to observe which translation provider/credential is active during key changes.
    internal var testTranslationProviderFactory: ((_ liveKey: String?, _ analysisKey: String?) throws -> any ReasoningProvider)?
    func setTranscriptTranslation(_ target: TranscriptTranslationStore.Language?) {
        guard let target else {
            translation.stop()
            translationCredentialReference = nil
            return
        }
        do {
            let credentialReference = try? settings.analysisCredentialReference()
            let translationSettings = Self.lightweightThinking(settings)
            let provider: any ReasoningProvider
            if let testTranslationProviderFactory {
                provider = try testTranslationProviderFactory(answerLiveKey, cachedAnalysisKey)
            } else if isMock {
                provider = mockReasoning ?? MockReasoningProvider()
            } else {
                provider = try ReasoningProviderFactory.make(settings: translationSettings, liveKey: answerLiveKey, analysisKey: cachedAnalysisKey)
            }
            translationCredentialReference = credentialReference
            translation.start(target: target, provider: provider, lines: transcript.lines)
            translation.updatePreview(transcript.partialYou, speaker: .you)
            translation.updatePreview(transcript.partialThem, speaker: settings.mode == .inPerson ? .room : .them)
        } catch { statusMessage = error.localizedDescription }
    }
    let suggestion = SuggestionStore() // Stable display projection; requests own separate stores.
    struct AnswerRecord: Identifiable {
        let id: UUID
        let questionID: UUID
        let automatic: Bool
        var sourceFragmentID: String? = nil
        let createdAt: Date
        let store: SuggestionStore
        var viewed: Bool
        /// The other side added to the question, so this answer covers both parts.
        var merged = false
    }
    @Published private(set) var answerRevision = 0
    @Published private(set) var answers: [AnswerRecord] = []
    @Published private(set) var selectedAnswerID: UUID?
    @Published private(set) var answerIsRunning = false
    @Published private(set) var queuedQuestionCount = 0
    @Published private(set) var skippedQuestionCount = 0
    private var questions = QuestionCoordinator()
    /// The other side's current question turn: it lasts until you speak (or, in person, a short gap).
    private var questionTurn: (speaker: Speaker?, answerID: UUID, lastQuestionAt: Date)?
    private var lastOwnSpeechAt: Date?
    /// Answers whose question was extended and answered again; kept in history.
    private var supersededAnswerIDs = Set<UUID>()
    private var mergedAnswerIDs = Set<UUID>()
    /// A completed answer can still be updated for this long while you have not spoken.
    var turnQuietSeconds: TimeInterval = 15
    /// In person (one shared microphone) or with the microphone off, a turn is only a short gap between questions.
    var roomTurnSeconds: TimeInterval = 8
    private var queueWake: Task<Void, Never>?
    private var answerTimeout: Task<Void, Never>?
    private var activeStore: SuggestionStore?
    var answerTimeoutSeconds: Double = 90
    var unreadAnswerCount: Int { answers.filter { !$0.viewed }.count }
    var previousAnswerID: UUID? {
        guard let index = answers.firstIndex(where: { $0.id == selectedAnswerID }), index > 0 else { return nil }
        return answers[index - 1].id
    }
    func selectAnswer(_ id: UUID) {
        guard let index = answers.firstIndex(where: { $0.id == id }) else { return }
        selectedAnswerID = id; answers[index].viewed = true
        suggestion.copy(from: answers[index].store)
    }
    func showNextAnswer() {
        if let next = answers.first(where: { !$0.viewed }) { selectAnswer(next.id) }
        else if let index = answers.firstIndex(where: { $0.id == selectedAnswerID }), index + 1 < answers.count { selectAnswer(answers[index + 1].id) }
    }
    private func publishAnswer(_ id: UUID, store: SuggestionStore) {
        if selectedAnswerID == id { suggestion.copy(from: store) }
        if !store.isLoading, let sessionID = archivedAnswerSessions[id], let record = answers.first(where: { $0.id == id }) {
            let snapshot = archiveAnswer(record)
            sessions.update(sessionID) { session in
                guard let index = session.answers?.firstIndex(where: { $0.id == id }) else { return }
                session.answers?[index] = snapshot
            }
        }
        answerRevision &+= 1
    }
    private func syncQueuedAnswers() {
        let ids = Set(questions.pending.map(\.answerID))
        for record in answers where record.store.state == .queued && !ids.contains(record.id) {
            record.store.interrupt(ServiceGuide.text("Merged or skipped before generation.", "已合并或跳过，未发起生成。", settings.language))
        }
        for item in questions.pending {
            if let existing = answers.first(where: { $0.id == item.answerID }) {
                existing.store.prepare(question: item.query)
            } else {
                let store = SuggestionStore(); store.prepare(question: item.query)
                sessionAnswerIDs.insert(item.answerID)
                answers.append(AnswerRecord(id: item.answerID, questionID: item.id, automatic: true, sourceFragmentID: item.sourceID,
                                            createdAt: item.receivedAt, store: store, viewed: false, merged: mergedAnswerIDs.contains(item.answerID)))
            }
        }
        answerRevision &+= 1
    }
    private func drainQuestions() {
        queueWake?.cancel(); queueWake = nil
        // Waits while the other side is still talking, not while you are: you may be filling the
        // pause or starting your answer, and the suggestion should already be on its way.
        guard !answerIsRunning, isRunning, settings.automaticSuggestions, !isShuttingDown,
              speakingSources.subtracting([.you]).isEmpty else { return }
        if let item = questions.take() {
            queuedQuestionCount = questions.pending.count; skippedQuestionCount = questions.droppedCount
            request(query: item.query, mode: .reply, speaker: item.speaker, delegationID: item.delegationID,
                    automatic: true, contextOverride: item.context, pipelineTrace: item.trace, scheduled: item)
            syncQueuedAnswers()
        } else {
            syncQueuedAnswers()
            queuedQuestionCount = questions.pending.count; skippedQuestionCount = questions.droppedCount
            if let next = questions.pending.first {
                let delay = max(0.01, next.readyAt.timeIntervalSinceNow)
                queueWake = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
                    self?.drainQuestions()
                }
            }
        }
    }
    let sessions: SessionStore
    let hotkeys: HotkeyStore
    let localModels: LocalModelManager
    let onboarding: OnboardingStore
    let updates: AppUpdateController
    let laya: LayaRuntimeManager
    private let layaPredictor: ((String, String) async throws -> Double)?
    private let mockReasoning: (any ReasoningProvider)?
    private let mockEmbedding: (any EmbeddingProvider)?
    private let credentialReader: (@Sendable (CredentialReference, Bool) async throws -> CredentialState)?
    private let credentialSaver: (@Sendable (String, CredentialReference) async throws -> Void)?
    private let credentialRemover: (@Sendable (CredentialReference) async throws -> Void)?
    private let emitMockConversation: Bool
    private lazy var layaGate: LayaTriggerController = {
        let gate = LayaTriggerController(predict: { [weak self] text, context in
            guard let self else { throw CancellationError() }
            return try await self.scoreLayaText(text, context: context)
        }, onTrigger: { [weak self] input in self?.dispatchLaya(input) ?? true })
        gate.onError = { [weak self] _ in
            guard let self else { return }
            self.statusMessage = ServiceGuide.text("Laya unavailable — manual generation remains available. Check Live services settings.", "Laya 暂不可用，仍可手动生成回答。请检查“实时服务”设置。", self.settings.language)
        }
        gate.onEvent = { [weak self] event in self?.recordLaya(event) }
        gate.onDecision = { [weak self] score in
            guard let self else { return }
            self.layaLastScore = score
            self.layaMeter.record(score)
            // Numbers only: why an automatic answer did or did not follow is otherwise lost on quit.
            DebugLog.log(String(format: "laya.score value=%.3f threshold=%.2f", score, self.settings.layaThreshold))
        }
        gate.onTrace = { trace, stage in DebugLog.log(trace.logLine(stage)) }
        return gate
    }()
    let appleSpeech: AppleSpeechManager
    private var localEmbedding: LocalEmbeddingProvider?
    private var retrievalPreparationTask: Task<Void, Never>?
    @Published private(set) var isPreparingRetrieval = false
    @Published private(set) var retrievalLoadFailed = false
    @Published private(set) var speechRuntime: CapabilityRuntimeState = .idle
    private var speechVerificationTask: Task<Void, Never>?
    @Published private(set) var speechVerificationError: String?
    /// Loads the same local recognizer used for listening, without opening audio devices.
    func verifyOnboardingSpeech() {
        guard !isMock, !isRunning, !isTransitioning, speechVerificationTask == nil,
              let kind = settings.listeningService.localModel, localModels.installed.contains(kind) else { return }
        let service = settings.listeningService
        let epoch = liveEpoch
        speechRuntimeService = service
        speechRuntime = .loading
        speechVerificationError = nil
        speechVerificationTask = Task { [weak self] in
            guard let self else { return }
            let provider = LocalLiveProvider(directory: kind.location(in: self.localModels.root), speaker: .room,
                contextual: kind == .terminologySpeech, terms: self.activeProfessionalTerms)
            do {
                try await provider.prepare()
                try Task.checkCancellation()
                if self.liveEpoch == epoch && !self.isRunning && self.speechRuntimeService == service {
                    self.speechRuntime = .ready
                }
            } catch {
                if self.liveEpoch == epoch && !self.isRunning && self.speechRuntimeService == service {
                    self.speechRuntime = .failed
                    self.speechVerificationError = error.localizedDescription
                }
            }
            await provider.disconnect()
            self.speechVerificationTask = nil
            if !self.isShuttingDown, self.onboarding.state.step == .models,
               !self.onboarding.state.prefersTyping, self.settings.listeningService != service,
               self.currentSpeechRuntime == .idle { self.verifyOnboardingSpeech() }
        }
    }
    private var speechRuntimeService: ListeningService?
    private var speechRuntimeLanguage: AppleSpeechLanguage?
    var currentSpeechRuntime: CapabilityRuntimeState {
        guard speechRuntimeService == settings.listeningService,
              settings.listeningService != .apple || speechRuntimeLanguage == settings.appleSpeechLanguage else { return .idle }
        return speechRuntime
    }
    var currentKnowledgeRuntime: CapabilityRuntimeState {
        if isPreparingRetrieval { return .loading }
        if localEmbedding?.isPrepared == true { return .ready }
        if retrievalLoadFailed { return .failed }
        switch localModels.embeddingVerification {
        case .idle: return .idle
        case .checking: return .loading
        case .ready: return .ready
        case .failed: return .failed
        }
    }
    let systemAudio = AudioCaptureManager()
    let mic = MicCaptureManager()
    private let systemFlow = AudioFlowMonitor(), micFlow = AudioFlowMonitor()
    var systemFlowSnapshot: AudioFlowMonitor.Snapshot { systemFlow.snapshot() }
    var micFlowSnapshot: AudioFlowMonitor.Snapshot { micFlow.snapshot() }
    /// Test-only provider override to exercise the real capture → live provider → stop/restart lifecycle.
    var testLiveProviderFactory: ((Speaker) -> any LiveProvider)?
    /// Far-end reference for Remote mode: content-free energy frames of both sources.
    let echo = EchoMonitor()
    /// A Remote-mode microphone turn. Until it shows speech the far end cannot explain, it is
    /// treated as possible speaker echo and does not act as the user's own speech.
    private struct OwnTurn { let startedAt: TimeInterval; var speaking: Bool; var endedAt: TimeInterval? = nil; var confirmed = false; var held = false; var text: String? }
    private static let ownTurnStaleSeconds: TimeInterval = 3.0
    private var ownTurn: OwnTurn?
    /// What the far end's recognizer produced in the last seconds, in memory only (never stored or logged).
    private var farEndTexts: [(at: TimeInterval, text: String)] = []
    private var ownTurnCheck: Task<Void, Never>?
    /// Persistent while listening when a selected source is missing (Remote mode without system audio).
    @Published private(set) var captureNotice: String?
    nonisolated static let systemAudioMissingNotice = "System audio is not being captured. Only your microphone is transcribed; the other side may be missing or appear as You."
    nonisolated static func captureNotice(mode: OperatingMode, systemCapturing: Bool, micCapturing: Bool) -> String? {
        mode == .remote && !systemCapturing && micCapturing ? systemAudioMissingNotice : nil
    }
    /// Sources whose capture began in this listening session and still owe an audio summary.
    private var flowSources: [Speaker] = []
    private var audioCheckTask: Task<Void, Never>?
    let isMock: Bool
    /// `.standard` in the real app; an isolated suite in mock and preview runs.
    let settingsDefaults: UserDefaults
    private(set) var knowledge: KnowledgeIndex?
    private var systemLive: (any LiveProvider)?
    private var micLive: (any LiveProvider)?
    private var conversation = ConversationState()
    private var answerTask: Task<Void, Never>?
    private var questionTask: Task<Void, Never>?
    private var requestID = UUID()
    private var credentialRevision = UUID()
    private var cachedKey: String?
    private var cachedAnalysisKey: String?
    /// Knowledge indexing's OpenAI key, read from `settings.indexKeySource`.
    private var cachedIndexKey: String?
    private var indexCredentialRevision = UUID()
    private var analysisCredentialRevision = UUID()
    private var analysisCredentialReference: CredentialReference?
    private var isShuttingDown = false
    private var transitionDepth = 0
    private var activeMicToggleRevision: UUID?
    private var isTogglingMic: Bool { activeMicToggleRevision != nil }
    private var micToggleRevision = UUID()
    private var micToggleTask: Task<Void, Never>?
    private var knowledgeTask: Task<Void, Never>?
    private var knowledgeDeleteTasks: [UUID: Task<Void, Never>] = [:]
    private var layaPartialTask: Task<Void, Never>?
    private var pendingLayaPartial: (speaker: Speaker, partial: String)?
    private var lastLayaPartialSubmissionAt: TimeInterval = 0
    var layaPartialThrottleInterval: TimeInterval = 0.25
    var shutdownSubsystemTimeoutSeconds: TimeInterval = 2.5
    private var startupCheckStarted = false
    private var startupCheckTask: Task<Void, Never>?
    private struct PendingSessionSnapshot {
        let id: UUID
        let startedAt: Date
        let endedAt: Date
        let lines: [SessionLine]
        let fragments: [TranscriptFragment]
        let answers: [SessionAnswer]
        let wasVoice: Bool
    }
    private var sessionArchiveID = UUID()
    private var sessionSaveTask: Task<Bool, Never>?
    @Published private(set) var hasPendingUnsavedSession = false
    private var sessionStartedAt: Date?
    private var sessionWasVoice = false
    /// The last archived session. Start (or a typed question) after Stop continues it: same
    /// history record, transcript, conversation and answers stay. ↻ or quitting ends it.
    private var resumableSession: (id: UUID, startedAt: Date, wasVoice: Bool, answerIDs: Set<UUID>)?
    /// Opens the session that new speech or answers belong to: the archived one when it can be
    /// continued (still in history), otherwise a new one.
    private func beginOrResumeSession(voice: Bool) {
        if let resumable = resumableSession, sessions.sessions.contains(where: { $0.id == resumable.id }) {
            sessionArchiveID = resumable.id; sessionStartedAt = resumable.startedAt
            sessionWasVoice = resumable.wasVoice || voice; sessionAnswerIDs = resumable.answerIDs
        } else {
            // Deleted from history meanwhile: the visible conversation stays, history starts anew.
            resumableSession = nil
            sessionStartedAt = Date(); sessionWasVoice = voice; sessionAnswerIDs = []
        }
    }
    private var sessionAnswerIDs = Set<UUID>()
    private var archivedAnswerSessions: [UUID: UUID] = [:]
    private var namingGenerations: [UUID: UUID] = [:]
    private var namingTasks: [UUID: Task<Void, Never>] = [:]
    private var liveEpoch = UUID()
    private var activeDelegations = Set<String>()
    private var speakingSources = Set<Speaker>()
    private var incompleteLocalStop = false
    private var pendingAutomatic: (speaker: Speaker, id: String, deadline: Date)?
    private var cancellables = Set<AnyCancellable>()
    private var mockTask: Task<Void, Never>?

    @Published var settings = AppSettings() {
        didSet {
            settings.save(defaults: settingsDefaults)
            if oldValue.reasoningService != settings.reasoningService || oldValue.analysisModel != settings.analysisModel ||
                (try? oldValue.analysisCredentialReference()) != (try? settings.analysisCredentialReference()) {
                translation.stop()
                translationCredentialReference = nil
            }
            if oldValue.professionalTerms != settings.professionalTerms || oldValue.professionalTermsEnabled != settings.professionalTermsEnabled {
                let terms = activeProfessionalTerms
                (systemLive as? LocalLiveProvider)?.updateTerms(terms, displayTerms: settings.professionalTermsEnabled ? settings.professionalTerms : [])
                (micLive as? LocalLiveProvider)?.updateTerms(terms, displayTerms: settings.professionalTermsEnabled ? settings.professionalTerms : [])
            }
            if oldValue.layaThreshold != settings.layaThreshold { laya.updateThreshold(settings.layaThreshold) }
            if oldValue.automaticSuggestions != settings.automaticSuggestions ||
                oldValue.scenario != settings.scenario ||
                oldValue.mode != settings.mode || oldValue.listeningService != settings.listeningService {
                questions.clear(); questionTurn = nil; queueWake?.cancel(); queuedQuestionCount = 0
                // Release a loaded Laya once nothing selects it. Configuration changes while idle
                // must not cancel model installation or warmup, so only a finished load is released.
                invalidateAutomaticTrigger(releaseRuntime: !layaSelected && (isRunning || laya.isReady))
                configureAutomaticTrigger()
            } else if oldValue.layaThreshold != settings.layaThreshold {
                configureAutomaticTrigger(prepare: false)
            }
            if answerIsRunning && !settings.isEnabled(activeStore?.mode ?? suggestion.mode) { cancelAnswer() }
            if oldValue.requiresOpenAIKey != settings.requiresOpenAIKey {
                if settings.requiresOpenAIKey {
                    if !hasAPIKey || cachedKey == nil { refreshKeyState() }
                } else if !settings.isOpenAIAnalysis {
                    credentialRevision = UUID(); isCheckingKey = false; cachedKey = nil; hasAPIKey = false; keyNeedsAuthorization = false
                    keyStatus = "OpenAI is not required by the selected local services."
                }
            } else if !oldValue.isOpenAIAnalysis && settings.isOpenAIAnalysis && !hasAPIKey && !isCheckingKey && !isMock {
                refreshKeyState()
            }
            if oldValue.reasoningService != settings.reasoningService ||
                (try? oldValue.analysisCredentialReference()) != (try? settings.analysisCredentialReference()) {
                refreshAnalysisKeyState()
            }
            if oldValue.speechKeySource != settings.speechKeySource { refreshKeyState() }
            if oldValue.indexKeySource != settings.indexKeySource
                || (oldValue.embeddingService != settings.embeddingService && settings.embeddingService == .openAI) {
                refreshIndexKeyState()
            }
            if oldValue.knowledgeMode != settings.knowledgeMode {
                if settings.knowledgeMode.usesKnowledgeBase { prepareLocalRetrieval() }
                else { retrievalPreparationTask?.cancel() }
            }
            if oldValue.embeddingService != settings.embeddingService || oldValue.embeddingModel != settings.embeddingModel {
                embeddingVerificationEpoch = UUID(); embeddingVerificationTask?.cancel(); embeddingVerificationTask = nil
                embeddingVerification = .idle
                prepareLocalRetrieval()
            }
        }
    }
    @Published var isRunning = false
    @Published var isTransitioning = false
    @Published private(set) var embeddingVerification: ServiceVerification = .idle
    private var embeddingVerificationTask: Task<Void, Never>?
    private var embeddingVerificationEpoch = UUID()
    @Published var hasAPIKey = false
    @Published var isCheckingKey = false
    @Published var keyNeedsAuthorization = false
    @Published var hasAnalysisKey = false
    @Published var hasIndexKey = false
    @Published var isCheckingIndexKey = false
    @Published var indexKeyNeedsAuthorization = false
    @Published var indexKeyStatus = "No credential available."
    @Published private(set) var indexKeyCheckFeedback: CredentialCheckFeedback?
    /// OpenAI slots known to hold a key (saved, or present but awaiting authorization). Drives
    /// which places another place can sync its key from.
    @Published private(set) var savedOpenAIKeySlots: Set<OpenAIKeySlot> = []
    @Published var discoveredAnalysisModels: [ReasoningService: [String]] = [:]
    @Published var discoveringAnalysisModels = false
    @Published var modelDiscoveryError: String? = nil
    @Published var isCheckingAnalysisKey = false
    @Published var analysisKeyNeedsAuthorization = false
    @Published var analysisKeyStatus = "No credential available."
    @Published private(set) var answerCredentialRevision = UUID()
    @Published private(set) var testingAnalysisConnection = false
    @Published private var analysisTestFailure: OnboardingConnectionFailure?
    private var failedAnalysisSettings: AppSettings?
    private var failedCredentialRevision: UUID?
    var analysisConnectionFailure: OnboardingConnectionFailure? {
        guard failedAnalysisSettings == settings, failedCredentialRevision == answerCredentialRevision else { return nil }
        return analysisTestFailure
    }
    @Published private(set) var verifiedAnalysisSettings: AppSettings?
    private var verifiedCredentialRevision: UUID?
    @Published private(set) var liveKeyCheckFeedback: CredentialCheckFeedback?
    @Published private(set) var analysisKeyCheckFeedback: CredentialCheckFeedback?
    @Published var keyStatus = "No credential available."
    @Published var statusMessage = "Ready — type a question or start listening"
    @Published var questionState = QuestionPhase.listening.rawValue
    @Published private(set) var layaGateStatus: LayaGateEvent = .idle
    private func recordLaya(_ event: LayaGateEvent) {
        // A late microphone echo final is diagnostic only. Keep the decision for the
        // remote question visible, including below-threshold and duplicate decisions.
        if ![.ownSpeechStarted, .ownSpeechEnded, .otherSpeechStarted, .otherSpeechEnded, .inputReceived, .received, .predictionStarted, .predictionCompleted, .discarded, .candidateRetired, .predictionRetired, .overlapKept, .echoIgnored, .echoHeld].contains(event) { layaGateStatus = event }
        if !isMock {
            LayaGateDiagnostics.record(event)
            if [.dispatched, .belowThreshold, .ownSpeech, .ownTranscript, .candidateRetired, .predictionRetired, .overlapKept, .staleCandidate,
                .duplicate, .expired, .busy, .echoHeld, .echoIgnored].contains(event) { DebugLog.log("laya.event \(event.rawValue)") }
        }
    }
    @Published private(set) var layaLastScore: Double?
    /// Drives the overlay's automatic-answer threshold meter.
    let layaMeter = LayaMeterStore()
    @Published var knowledgeDocuments: [KnowledgeDocument] = []
    @Published var isIndexing = false {
        didSet {
            if isIndexing { indexingFinishedAt = nil }
            else if oldValue { indexingFinishedAt = Date() }
        }
    }
    /// When the last indexing run ended; Knowledge collapses a successful run's status after a moment.
    @Published private(set) var indexingFinishedAt: Date?
    @Published private(set) var indexingProgress = 0.0
    @Published private(set) var indexingDocumentCount = 0
    @Published private(set) var indexingCompletedDocumentCount = 0
    @Published private(set) var indexingDocumentID: String?
    @Published private(set) var indexingSucceeded = false
    @Published var knowledgeMessage = ""
    @Published var micEnabled = true
    @Published private(set) var conversationGeneration = UUID()
    var onHotkeysChanged: (() -> Void)?
    var onHotkeyRecordingChanged: ((Bool) -> Void)?
    var onOpenSettings: (() -> Void)?
    @Published var overlayCaptureProtection: WindowCaptureProtection.Status = .disabled
    var onOpenOnboarding: (() -> Void)?
    var onShowOverlayTips: (() -> Void)?
    var onShowOverlay: ((_ automatic: Bool) -> Void)?

    init(mock: Bool = AppPaths.isMock,
         layaRoot: URL? = nil, layaPredictor: ((String, String) async throws -> Double)? = nil,
         mockReasoning: (any ReasoningProvider)? = nil,
         emitMockConversation: Bool = true, mockDefaults: UserDefaults? = nil,
         mockEmbedding: (any EmbeddingProvider)? = nil, mockKnowledgeDirectory: URL? = nil,
         credentialReader: (@Sendable (CredentialReference, Bool) async throws -> CredentialState)? = nil,
         credentialSaver: (@Sendable (String, CredentialReference) async throws -> Void)? = nil,
         credentialRemover: (@Sendable (CredentialReference) async throws -> Void)? = nil,
         sessionStoreRoot: URL? = nil, sessionAsyncIO: Bool? = nil) {
        isMock = mock
        sessions = SessionStore(root: sessionStoreRoot ?? AppPaths.dataDirectory(mock: mock).appendingPathComponent("sessions", isDirectory: true), asyncIO: sessionAsyncIO ?? !mock)
        self.credentialReader = mock ? credentialReader : nil
        self.credentialSaver = mock ? credentialSaver : nil
        self.credentialRemover = mock ? credentialRemover : nil
        updates = AppUpdateController(mock: mock)
        self.layaPredictor = mock ? layaPredictor : nil
        self.mockReasoning = mock ? mockReasoning : nil
        self.mockEmbedding = mock ? mockEmbedding : nil
        self.emitMockConversation = emitMockConversation
        let preview = AppPaths.isOnboardingPreview
        settingsDefaults = mock ? (mockDefaults ?? UserDefaults(suiteName: preview ? "com.livecopilot.onboarding-preview.preferences" : "com.livecopilot.mock")!) : .standard
        localModels = LocalModelManager(root: AppPaths.modelsDirectory(mock: mock), defaults: settingsDefaults)
        laya = LayaRuntimeManager(root: layaRoot ?? AppPaths.dataDirectory(mock: mock).appendingPathComponent("Laya", isDirectory: true), defaults: settingsDefaults)
        appleSpeech = AppleSpeechManager(defaults: settingsDefaults)
        onboarding = OnboardingStore(defaults: settingsDefaults, dataDirectory: AppPaths.dataDirectory(mock: mock))
        hotkeys = HotkeyStore(defaults: settingsDefaults)
        settings = AppSettings.load(defaults: settingsDefaults)
        laya.updateThreshold(settings.layaThreshold)
        if onboarding.isNewInstall && (!mock || preview) {
            settings.listeningService = .zipformer
            settings.embeddingService = .local
            settings.reasoningService = .separateOpenAI
            settings.automaticSuggestions = laya.state != .unsupported
            settings.save(defaults: settingsDefaults)


        }
        do { knowledge = try KnowledgeIndex(directory: (mock ? mockKnowledgeDirectory : nil) ?? AppPaths.dataDirectory(mock: mock).appendingPathComponent("knowledge")) }
        catch { knowledgeMessage = error.localizedDescription }
        if mock { hasAPIKey = true; keyStatus = "Mock providers — no credential needed."; statusMessage = "MOCK MODE — no API calls" }
        else if settings.requiresOpenAIKey { refreshKeyState() }
        else { keyStatus = "OpenAI is not required by the selected local services." }
        refreshAnalysisKeyState()
        refreshIndexKeyState()
        probeOpenAIKeySlots()
        systemAudio.onPCM16 = { [weak self] data, sessionID in
            Task { @MainActor in
                guard let self, self.liveEpoch == sessionID else { return }
                self.systemLive?.sendAudio(data)
            }
        }
        mic.onPCM16 = { [weak self] data, sessionID in
            Task { @MainActor in
                guard let self, self.liveEpoch == sessionID else { return }
                self.micLive?.sendAudio(data)
            }
        }
        systemAudio.flow = systemFlow; mic.flow = micFlow
        systemAudio.echo = echo; mic.echo = echo
        systemAudio.$lastError.compactMap { $0 }.sink { [weak self] message in self?.statusMessage = message }.store(in: &cancellables)
        mic.$lastError.compactMap { $0 }.sink { [weak self] message in self?.statusMessage = message }.store(in: &cancellables)
        systemAudio.$isCapturing.dropFirst().sink { [weak self] capturing in
            guard let self, !capturing, self.isRunning, !self.isTransitioning else { return }
            self.captureNotice = Self.captureNotice(mode: self.settings.mode, systemCapturing: false, micCapturing: self.mic.isCapturing)
            let provider = self.systemLive; self.systemLive = nil
            self.finishAudioFlow(.them, provider: provider)
            Task { await provider?.disconnect() }
            self.speakingSources.remove(.them)
            self.layaGate.reset()
            self.configureAutomaticTrigger(prepare: false)
            if !self.mic.isCapturing {
                self.isRunning = false
                self.invalidateAutomaticTrigger(releaseRuntime: !self.layaSelected)
                self.scheduleLayaIdleRelease()
                Task { @MainActor [weak self] in _ = await self?.saveSessionAsync() }
            }
        }.store(in: &cancellables)
        mic.$isCapturing.dropFirst().sink { [weak self] capturing in
            guard let self, !capturing, self.isRunning, !self.isTransitioning, !self.isTogglingMic else { return }
            let provider = self.micLive; self.micLive = nil
            let speaker: Speaker = self.settings.mode == .inPerson ? .room : .you
            self.finishAudioFlow(speaker, provider: provider)
            Task { await provider?.disconnect() }
            self.speakingSources.remove(speaker)
            if speaker == .you { self.endOwnTurn() }
            if self.settings.mode == .inPerson || !self.systemAudio.isCapturing {
                self.layaGate.reset()
                self.configureAutomaticTrigger(prepare: false)
            }
            if !self.systemAudio.isCapturing {
                self.isRunning = false
                self.invalidateAutomaticTrigger(releaseRuntime: !self.layaSelected)
                self.scheduleLayaIdleRelease()
                Task { @MainActor [weak self] in _ = await self?.saveSessionAsync() }
            }
        }.store(in: &cancellables)
        sessions.$lastError.compactMap { $0 }.sink { [weak self] message in self?.statusMessage = message }.store(in: &cancellables)
        $isRunning.removeDuplicates().sink { [weak self] running in
            guard let self else { return }
            // Meter sampling runs only while listening; idle overlays do no periodic work.
            if running {
                self.levels.start { [weak self] in
                    guard let self else { return (0, 0) }
                    return (self.micFlow.level(), self.systemFlow.level())
                }
            } else {
                self.levels.stop()
            }
        }.store(in: &cancellables)
        laya.$state.dropFirst().sink { [weak self] _ in
            // Published sends before mutation; read readiness on the next actor turn.
            Task { @MainActor [weak self] in
                self?.configureAutomaticTrigger(prepare: false)
                self?.scheduleLayaIdleRelease()
            }
        }.store(in: &cancellables)
        localModels.$installed.dropFirst().sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.prepareLocalRetrieval() }
        }.store(in: &cancellables)
        Task { await refreshKnowledge(); startIndexMigration() }
    }
    /// Verifies an installed Laya that has never loaded successfully, at launch or on the onboarding
    /// model step. A verified model is not preloaded: listening loads it, and status shows the last
    /// successful verification. One automatic attempt per coordinator lifetime; failures require an
    /// explicit retry. Never downloads. Installation already proceeds directly to worker.prepare().
    func prepareInstalledLayaIfNeeded() {
        guard !isMock, !isShuttingDown, !isRunning, !isTransitioning,
              settings.automaticSuggestions, settings.listeningService.isLocal,
              !onboarding.state.prefersTyping,
              laya.state == .installed, !laya.wasVerified else { return }
        laya.prepareInstalledOnce(enabled: true)
    }

    /// Idle time after which a loaded Laya (about 1 GB resident) is released. The next listening
    /// session loads it again.
    var layaIdleReleaseSeconds: TimeInterval = 600
    private var layaIdleRelease: Task<Void, Never>?
    /// Restarts the idle countdown while Laya is loaded and nothing is listening or testing it.
    private func scheduleLayaIdleRelease() {
        layaIdleRelease?.cancel(); layaIdleRelease = nil
        guard laya.isReady, !isRunning, !isShuttingDown else { return }
        let delay = layaIdleReleaseSeconds
        layaIdleRelease = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.layaIdleRelease = nil
            guard self.laya.isReady, !self.isRunning, !self.isTransitioning, !self.isTestingLaya, !self.isShuttingDown else {
                self.scheduleLayaIdleRelease(); return
            }
            self.laya.stop()
        }
    }

    /// Local transcribers use Laya; GPT-Live-1 owns its client delegation decisions.
    private var usesLaya: Bool { settings.listeningService.isLocal }
    /// Laya stays loaded between sessions while this holds, until the idle release; it is released
    /// at once when automatic suggestions or the local transcriber are turned off.
    private var layaSelected: Bool { settings.automaticSuggestions && usesLaya }
    private func invalidateAutomaticTrigger(releaseRuntime: Bool = true) {
        questions.clear(); questionTurn = nil; syncQueuedAnswers(); queueWake?.cancel(); queuedQuestionCount = 0; skippedQuestionCount = 0
        questionTask?.cancel(); questionTask = nil; pendingAutomatic = nil
        layaPartialTask?.cancel(); layaPartialTask = nil; pendingLayaPartial = nil; lastLayaPartialSubmissionAt = 0
        layaLastScore = nil
        layaMeter.reset()
        layaGate.reset()
        if releaseRuntime { laya.stop() }
    }
    private func configureAutomaticTrigger(prepare: Bool = true) {
        let selected = isRunning && settings.automaticSuggestions && usesLaya && !isShuttingDown
        if !selected { recordLaya(.disabled) }
        else if layaPredictor == nil && !laya.isReady { recordLaya(laya.isBusy ? .loading : .unavailable) }
        else if [.loading, .unavailable, .disabled].contains(layaGateStatus) { recordLaya(.idle) }
        layaGate.configure(enabled: selected && (laya.isReady || layaPredictor != nil),
                           threshold: settings.layaThreshold, cooldown: 0.75)
        if selected {
            for speaker in speakingSources { layaGate.setSpeaking(true, speaker: speaker) }
            if prepare && layaPredictor == nil && !laya.isReady && !laya.isBusy { laya.prepare() }
        }
    }
    private func manualIntervention() {
        questions.clear(); questionTurn = nil; syncQueuedAnswers(); queueWake?.cancel(); queuedQuestionCount = 0; skippedQuestionCount = 0
        pendingAutomatic = nil; questionTask?.cancel(); questionTask = nil
        layaGate.manualIntervention()
    }
    /// Shares live scoring, but never enters the live gate or calls a reasoning provider.
    func testLayaTrigger(text: String) async throws -> LayaDiagnosticResult {
        guard !isRunning, !isTransitioning, !isShuttingDown, !isTestingLaya else { throw LayaRuntimeError.unavailable }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 65536 else { throw LayaRuntimeError.invalidInput }
        isTestingLaya = true
        defer { isTestingLaya = false; scheduleLayaIdleRelease() }
        let threshold = settings.layaThreshold
        let start = ProcessInfo.processInfo.systemUptime
        if layaPredictor == nil { try await laya.prepareAndWait() }
        let prepared = ProcessInfo.processInfo.systemUptime
        let score = try await scoreLayaText(text, context: "")
        try Task.checkCancellation()
        return LayaDiagnosticResult(score: score, threshold: threshold,
                                    decision: .evaluate(score: score, threshold: threshold),
                                    preparationMS: (prepared - start) * 1000,
                                    predictionMS: (ProcessInfo.processInfo.systemUptime - prepared) * 1000)
    }
    @Published private(set) var isTestingLaya = false
    private func scoreLayaText(_ text: String, context: String) async throws -> Double {
        try Task.checkCancellation()
        let score: Double
        if let predict = layaPredictor { score = try await predict(text, context) }
        else { score = try await laya.predict(text: text, context: context) }
        guard score.isFinite, (0...1).contains(score) else {
            throw CopilotError.message("Laya returned an invalid confidence.")
        }
        return score
    }
    func cancelLayaRuntime() {
        invalidateAutomaticTrigger(releaseRuntime: false)
        laya.cancel()
        configureAutomaticTrigger(prepare: false)
    }
    private func submitLaya(speaker: Speaker, partial: String? = nil) {
        guard isRunning, !isShuttingDown, settings.automaticSuggestions, usesLaya else { return }
        recordLaya(.inputReceived)
        guard isMock || (speaker == .them ? systemAudio.isCapturing : mic.isCapturing) else { recordLaya(.captureInactive); return }
        if speaker == .you {
            layaPartialTask?.cancel(); layaPartialTask = nil; pendingLayaPartial = nil
            layaGate.ownTranscript(); recordLaya(.ownTranscript); return
        }
        // Very short ASR previews are often noise or an unfinished syllable.
        // They must not retire a complete question while the pause timer runs.
        if let partial, partial.trimmingCharacters(in: .whitespacesAndNewlines).count < 3 { recordLaya(.shortPreview); return }
        guard layaPredictor != nil || laya.isReady else { recordLaya(laya.isBusy ? .loading : .unavailable); return }
        if let partial {
            let now = ProcessInfo.processInfo.systemUptime
            let interval = max(0, layaPartialThrottleInterval)
            if interval > 0, now - lastLayaPartialSubmissionAt < interval {
                pendingLayaPartial = (speaker: speaker, partial: partial)
                if layaPartialTask == nil {
                    let wait = max(0.01, interval - (now - lastLayaPartialSubmissionAt))
                    let epoch = liveEpoch
                    layaPartialTask = Task { [weak self] in
                        do { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) } catch { return }
                        guard let self, self.liveEpoch == epoch, self.isRunning, !self.isShuttingDown else { return }
                        self.layaPartialTask = nil
                        guard let latest = self.pendingLayaPartial else { return }
                        self.pendingLayaPartial = nil
                        self.lastLayaPartialSubmissionAt = ProcessInfo.processInfo.systemUptime
                        self.submitLayaNow(speaker: latest.speaker, partial: latest.partial)
                    }
                }
                return
            }
            layaPartialTask?.cancel(); layaPartialTask = nil; pendingLayaPartial = nil
            lastLayaPartialSubmissionAt = now
        } else {
            layaPartialTask?.cancel(); layaPartialTask = nil; pendingLayaPartial = nil
            lastLayaPartialSubmissionAt = 0
        }
        submitLayaNow(speaker: speaker, partial: partial)
    }
    private func submitLayaNow(speaker: Speaker, partial: String?) {
        // Use the same caption grouping as dispatch, without mutating conversation state.
        var snapshot = conversation
        if let partial {
            let now = Date()
            let offset = Int(now.timeIntervalSince(sessionStartedAt ?? now) * 1000)
            _ = snapshot.append(.init(id: "laya-preview", speaker: speaker, text: " " + partial,
                                      startMS: offset, endMS: offset, receivedAt: now))
        }
        guard let text = snapshot.candidate(speaker: speaker, now: Date(), cooldown: 0, force: partial != nil, semanticDetection: true) else {
            recordLaya(snapshot.phase == .answered ? .ownTranscript : snapshot.phase == .duplicate ? .duplicate : .noCandidate)
            return
        }
        layaGate.submit(.init(text: text, context: snapshot.layaContext(speaker: speaker, now: Date(), force: partial != nil),
                              speaker: speaker, isFinal: partial == nil, answerContext: snapshot.context(),
                              sourceID: partial == nil ? snapshot.latestFragmentID(speaker: speaker) : nil))
    }
    private func dispatchLaya(_ input: LayaTriggerInput) -> Bool {
        guard isRunning, !isTransitioning, !isShuttingDown, usesLaya, settings.automaticSuggestions else { return true }
        guard let candidate = conversation.candidate(speaker: input.speaker, now: Date(), cooldown: 0, semanticDetection: true),
              candidate == input.text else { recordLaya(.staleCandidate); return true }
        recordLaya(.dispatched)
        // No fabricated OpenAI tool-call ID: Laya is an independent automatic origin.
        request(query: candidate, mode: .reply, speaker: input.speaker, automatic: true, contextOverride: input.answerContext ?? conversation.context(), pipelineTrace: input.trace)
        return true
    }
    /// Deterministic audio-free input for the existing mock mode and native integration tests.
    func receiveMockEvent(_ event: LiveEvent, speaker: Speaker) {
        guard isMock else { return }
        receive(event, speaker: speaker, epoch: liveEpoch)
    }
    #if DEBUG
    /// Screenshot fixtures only (`UIFixture`); real notices come from capture state.
    func applyFixtureCaptureNotice(_ notice: String?) {
        guard isMock else { return }
        captureNotice = notice
    }
    #endif
    @discardableResult func updateHotkey(_ combo: HotkeyCombo, for mode: SuggestionMode) -> Bool {
        guard hotkeys.set(combo, for: mode) else { return false }
        onHotkeysChanged?(); return true
    }
    @discardableResult func resetHotkey(_ mode: SuggestionMode) -> Bool {
        updateHotkey(HotkeyStore.defaultCombos[mode]!, for: mode)
    }
    @discardableResult func updateOverlayHotkey(_ combo: HotkeyCombo) -> Bool {
        guard hotkeys.setToggleOverlay(combo) else { return false }
        onHotkeysChanged?(); return true
    }
    @discardableResult func resetOverlayHotkey() -> Bool { updateOverlayHotkey(HotkeyStore.defaultToggleOverlay) }
    @discardableResult func updateListeningHotkey(_ combo: HotkeyCombo) -> Bool {
        guard hotkeys.setToggleListening(combo) else { return false }
        onHotkeysChanged?(); return true
    }
    @discardableResult func resetListeningHotkey() -> Bool { updateListeningHotkey(HotkeyStore.defaultToggleListening) }
    /// The global listening shortcut. Ignored while audio is still starting or stopping.
    func toggleListeningFromShortcut() {
        guard !isTransitioning, !isShuttingDown, !onboarding.isPresentingGuide else { return }
        Task { await toggle() }
    }
    @discardableResult func refreshKeyState(interactive: Bool = false) -> Task<Void, Never>? {
        guard !isCheckingKey else { return nil }
        liveKeyCheckFeedback = interactive ? .checking : nil
        if isMock && credentialReader == nil {
            hasAPIKey = true
            if interactive { liveKeyCheckFeedback = .found }
            return nil
        }
        answerCredentialRevision = UUID()
        isCheckingKey = true
        if !interactive { cachedKey = nil; hasAPIKey = false; keyNeedsAuthorization = false }
        keyStatus = "Checking Keychain…"
        let revision = UUID(); credentialRevision = revision
        return Task {
            defer { if credentialRevision == revision { isCheckingKey = false } }
            do {
                // A locked Keychain or its access prompt must never freeze the native UI.
                let slot = settings.speechKeySource
                let result = try await readCredential(slot.reference, interactive: interactive)
                let key = result.key
                guard credentialRevision == revision else { return }
                noteSlot(slot, present: key != nil || result.needsAuthorization)
                cachedKey = key; hasAPIKey = key != nil
                DebugLog.log("credential.ready role=live available=\(hasAPIKey)")
                keyNeedsAuthorization = result.needsAuthorization
                keyStatus = result.message
                if interactive { liveKeyCheckFeedback = .resolve(checking: false, available: hasAPIKey, authorization: keyNeedsAuthorization, status: keyStatus) }
                if key == nil { statusMessage = result.needsAuthorization ? result.message : "No key available — open Settings to configure Keychain." }
                if let key, !interactive { runStartupCheckIfRequested(key: key) }
            } catch {
                guard credentialRevision == revision else { return }
                cachedKey = nil; hasAPIKey = false; statusMessage = error.localizedDescription
                keyStatus = error.localizedDescription
                if interactive { liveKeyCheckFeedback = .failed }
            }
        }
    }
    @discardableResult func refreshAnalysisKeyState(interactive: Bool = false) -> Task<Void, Never>? {
        analysisKeyCheckFeedback = interactive ? .checking : nil
        answerCredentialRevision = UUID()
        let revision = UUID(); analysisCredentialRevision = revision
        if !interactive { cachedAnalysisKey = nil; hasAnalysisKey = false; analysisKeyNeedsAuthorization = false }
        isCheckingAnalysisKey = false
        guard !isMock || credentialReader != nil else {
            hasAnalysisKey = true; analysisKeyStatus = "Mock providers — no credential needed."
            if interactive { analysisKeyCheckFeedback = .found }
            return nil
        }
        do {
            let reference = try settings.analysisCredentialReference()
            analysisCredentialReference = reference
            isCheckingAnalysisKey = true
            analysisKeyStatus = "Checking Keychain…"
            return Task {
                defer { if analysisCredentialRevision == revision { isCheckingAnalysisKey = false } }
                do {
                    let result = try await readCredential(reference, interactive: interactive)
                    let key = result.key
                    guard analysisCredentialRevision == revision else { return }
                    if let slot = OpenAIKeySlot.allCases.first(where: { $0.reference == reference }) {
                        noteSlot(slot, present: key != nil || result.needsAuthorization)
                    }
                    cachedAnalysisKey = key; hasAnalysisKey = key != nil
                    DebugLog.log("credential.ready role=analysis available=\(hasAnalysisKey)")
                    analysisKeyNeedsAuthorization = result.needsAuthorization
                    analysisKeyStatus = result.message
                    if interactive { analysisKeyCheckFeedback = .resolve(checking: false, available: hasAnalysisKey, authorization: analysisKeyNeedsAuthorization, status: analysisKeyStatus) }
                } catch {
                    guard analysisCredentialRevision == revision else { return }
                    cachedAnalysisKey = nil; hasAnalysisKey = false
                    analysisKeyStatus = error.localizedDescription
                    if interactive { analysisKeyCheckFeedback = .failed }
                }
            }
        } catch {
            analysisKeyStatus = error.localizedDescription
            if interactive { analysisKeyCheckFeedback = .failed }
            return nil
        }
    }
    /// Knowledge indexing's OpenAI key, from the slot `settings.indexKeySource` names.
    @discardableResult func refreshIndexKeyState(interactive: Bool = false) -> Task<Void, Never>? {
        indexKeyCheckFeedback = interactive ? .checking : nil
        let revision = UUID(); indexCredentialRevision = revision
        if !interactive { cachedIndexKey = nil; hasIndexKey = false; indexKeyNeedsAuthorization = false }
        isCheckingIndexKey = false
        guard !isMock || credentialReader != nil else {
            hasIndexKey = true; indexKeyStatus = "Mock providers — no credential needed."
            if interactive { indexKeyCheckFeedback = .found }
            return nil
        }
        guard settings.embeddingService == .openAI || interactive else {
            indexKeyStatus = "OpenAI is not required by the selected local services."
            return nil
        }
        let slot = settings.indexKeySource
        isCheckingIndexKey = true
        indexKeyStatus = "Checking Keychain…"
        return Task {
            defer { if indexCredentialRevision == revision { isCheckingIndexKey = false } }
            do {
                let result = try await readCredential(slot.reference, interactive: interactive)
                guard indexCredentialRevision == revision else { return }
                noteSlot(slot, present: result.key != nil || result.needsAuthorization)
                if cachedIndexKey != result.key { resetEmbeddingVerification() }
                cachedIndexKey = result.key; hasIndexKey = result.key != nil
                DebugLog.log("credential.ready role=index available=\(hasIndexKey)")
                indexKeyNeedsAuthorization = result.needsAuthorization
                indexKeyStatus = result.message
                if interactive { indexKeyCheckFeedback = .resolve(checking: false, available: hasIndexKey, authorization: indexKeyNeedsAuthorization, status: indexKeyStatus) }
                if hasIndexKey && settings.embeddingService == .openAI && !isMock { await verifyEmbeddingIfNeeded() }
            } catch {
                guard indexCredentialRevision == revision else { return }
                cachedIndexKey = nil; hasIndexKey = false
                indexKeyStatus = error.localizedDescription
                if interactive { indexKeyCheckFeedback = .failed }
            }
        }
    }
    private func resetEmbeddingVerification() {
        embeddingVerificationEpoch = UUID(); embeddingVerificationTask?.cancel(); embeddingVerificationTask = nil; embeddingVerification = .idle
    }
    private func noteSlot(_ slot: OpenAIKeySlot, present: Bool) {
        if present { savedOpenAIKeySlots.insert(slot) } else { savedOpenAIKeySlots.remove(slot) }
    }
    /// Which slots hold a key, without prompting: lets every place offer "sync from" choices even
    /// for slots no current service reads.
    func probeOpenAIKeySlots() {
        if isMock && credentialReader == nil { savedOpenAIKeySlots = Set(OpenAIKeySlot.allCases); return }
        Task {
            for slot in OpenAIKeySlot.allCases {
                guard let result = try? await readCredential(slot.reference, interactive: false) else { continue }
                noteSlot(slot, present: result.key != nil || result.needsAuthorization)
            }
        }
    }
    /// Places (in use) that read `slot` other than `place` itself: who loses their key if it goes.
    func placesSyncing(from slot: OpenAIKeySlot, excluding place: OpenAIKeySlot) -> [OpenAIKeySlot] {
        OpenAIKeySlot.allCases.filter { other in
            other != place && settings.openAIKeySource(for: other) == slot && openAIKeyInUse(other)
        }
    }
    func openAIKeyInUse(_ place: OpenAIKeySlot) -> Bool {
        switch place {
        case .speech: return settings.listeningService == .openAI
        case .index: return settings.embeddingService == .openAI
        case .answers: return settings.isOpenAIAnalysis
        }
    }
    /// After a slot's key is saved or removed, every place reading that slot follows at once.
    private func adoptOpenAIKey(_ value: String?, in slot: OpenAIKeySlot) {
        noteSlot(slot, present: value != nil)
        answerCredentialRevision = UUID()
        if settings.speechKeySource == slot {
            credentialRevision = UUID(); isCheckingKey = false
            cachedKey = value; hasAPIKey = value != nil; keyNeedsAuthorization = false
            keyStatus = value == nil ? "No credential available." : "Saved in macOS Keychain."
        }
        if settings.indexKeySource == slot {
            indexCredentialRevision = UUID(); isCheckingIndexKey = false
            cachedIndexKey = value; hasIndexKey = value != nil; indexKeyNeedsAuthorization = false
            indexKeyStatus = value == nil ? "No credential available." : "Saved in macOS Keychain."
            resetEmbeddingVerification()
            if value != nil && !isMock && settings.embeddingService == .openAI { Task { await self.verifyEmbeddingIfNeeded() } }
        }
        if (try? settings.analysisCredentialReference()) == slot.reference {
            analysisCredentialRevision = UUID(); isCheckingAnalysisKey = false
            cachedAnalysisKey = value; hasAnalysisKey = value != nil; analysisKeyNeedsAuthorization = false
            analysisKeyStatus = value == nil ? "No credential available." : "Saved in macOS Keychain."
        }
    }
    private func readCredential(_ reference: CredentialReference, interactive: Bool) async throws -> CredentialState {
        if let credentialReader { return try await credentialReader(reference, interactive) }
        return try await CredentialVault.shared.read(reference, interactive: interactive)
    }
    func clearCredentialCheckFeedback(analysis: Bool, place: OpenAIKeySlot = .speech) {
        if analysis { analysisKeyCheckFeedback = nil } else if place == .index { indexKeyCheckFeedback = nil } else { liveKeyCheckFeedback = nil }
    }
    /// Saves into the place's own slot (`place` for speech or indexing; the answers reference when
    /// `analysis`). Places syncing from that slot pick the new key up immediately.
    func saveCredential(_ value: String, analysis: Bool, place: OpenAIKeySlot = .speech) async throws {
        guard !isMock || credentialSaver != nil else { return }
        let reference = analysis ? try settings.analysisCredentialReference() : place.reference
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        clearCredentialCheckFeedback(analysis: analysis, place: place)
        if let credentialSaver { try await credentialSaver(value, reference) }
        else { try await CredentialVault.shared.save(value, for: reference) }
        answerCredentialRevision = UUID()
        if let slot = OpenAIKeySlot.allCases.first(where: { $0.reference == reference }) {
            adoptOpenAIKey(value, in: slot)
        } else if (try? settings.analysisCredentialReference()) == reference {
            analysisCredentialRevision = UUID(); isCheckingAnalysisKey = false
            cachedAnalysisKey = value; hasAnalysisKey = true; analysisKeyNeedsAuthorization = false; analysisKeyStatus = "Saved in macOS Keychain."
        }
        if translation.enabled, translationCredentialReference == reference {
            setTranscriptTranslation(translation.target)
        }
    }
    var hasAnswerCredential: Bool { hasAnalysisKey }
    /// The key answers use when they sync from speech recognition (`.sharedOpenAI`): the answers
    /// place reads the speech recognition slot itself, so prefer its own read over the speech
    /// place's (which may sync from yet another slot).
    private var answerLiveKey: String? { cachedAnalysisKey ?? cachedKey }
    var isAnalysisConnectionVerified: Bool {
        guard let verifiedAnalysisSettings, verifiedCredentialRevision == answerCredentialRevision else { return false }
        return settings.reasoningService == verifiedAnalysisSettings.reasoningService &&
            settings.analysisModel == verifiedAnalysisSettings.analysisModel &&
            (try? settings.analysisCredentialReference()) == (try? verifiedAnalysisSettings.analysisCredentialReference()) &&
            settings.reasoningEffort == verifiedAnalysisSettings.reasoningEffort &&
            settings.analysisProcessing == verifiedAnalysisSettings.analysisProcessing &&
            settings.deepSeekEffort == verifiedAnalysisSettings.deepSeekEffort &&
            settings.presetConnection == verifiedAnalysisSettings.presetConnection
    }

    var isKnowledgeServiceVerified: Bool {
        settings.embeddingService == .local ? localModels.embeddingVerification.isReady : hasAPIKey && embeddingVerification.isReady
    }
    var knowledgeNeedsReindex: Bool {
        knowledgeDocuments.contains { $0.embeddingModel != settings.selectedEmbeddingIdentity }
    }
    /// Re-checks downloaded models so Settings shows current readiness without visiting each page.
    /// Results already known are shown meanwhile; nothing is downloaded.
    func refreshModelReadiness() async {
        if settings.listeningService == .apple { await appleSpeech.refresh(settings.appleSpeechLanguage) }
        localModels.refresh()
        if settings.embeddingService == .local, localModels.installed.contains(.embedding) {
            await localModels.verifyEmbeddingIfNeeded()
        }
    }
    func verifyEmbeddingIfNeeded() async {
        if settings.embeddingService == .local { await localModels.verifyEmbeddingIfNeeded() }
        else if hasIndexKey && embeddingVerification == .idle { try? await testEmbeddingConnection() }
    }
    /// Uses fixed text only. Existing documents and indexes are not modified.
    func testEmbeddingConnection() async throws {
        if let embeddingVerificationTask {
            await embeddingVerificationTask.value
            try Task.checkCancellation()
            if case .failed(let message) = embeddingVerification { throw CopilotError.message(message) }
            guard embeddingVerification.isReady else { throw CancellationError() }
            return
        }
        let model = settings.embeddingModel, savedKey = cachedIndexKey
        guard isMock || cachedIndexKey != nil else {
            throw CopilotError.message("No OpenAI key for knowledge indexing. Save one, or sync it from another service, in Services.")
        }
        let key = isMock ? "mock" : cachedIndexKey!
        let epoch = UUID(); embeddingVerificationEpoch = epoch
        embeddingVerification = .checking
        let operation = Task { @MainActor in
            do {
                let provider: any EmbeddingProvider = isMock ? (mockEmbedding ?? MockEmbeddingProvider()) : OpenAIEmbeddingProvider(key: key, model: model)
                try await EmbeddingConnectionProbe.run(provider: provider)
                try Task.checkCancellation()
                guard epoch == embeddingVerificationEpoch, cachedIndexKey == savedKey, model == settings.embeddingModel, settings.embeddingService == .openAI else { return }
                embeddingVerification = .ready
            } catch {
                guard !Task.isCancelled, epoch == embeddingVerificationEpoch, cachedIndexKey == savedKey, model == settings.embeddingModel, settings.embeddingService == .openAI else { return }
                embeddingVerification = .failed(error.localizedDescription)
            }
        }
        embeddingVerificationTask = operation
        await withTaskCancellationHandler { await operation.value } onCancel: { operation.cancel() }
        // A cancelled/replaced test must not reset a newer task or publish success.
        guard epoch == embeddingVerificationEpoch, cachedIndexKey == savedKey, model == settings.embeddingModel else { throw CancellationError() }
        embeddingVerificationTask = nil
        if Task.isCancelled { embeddingVerification = .idle; throw CancellationError() }
        if case .failed(let message) = embeddingVerification { throw CopilotError.message(message) }
    }

    /// Explicit connection check; never captures or transmits microphone/system audio.
    func testLiveConnection() async throws {
        guard !isRunning, !isMock else {
            throw CopilotError.message("Stop listening before testing the speech connection.")
        }
        let testedSettings = settings, revision = credentialRevision
        let provider = OpenAILiveProvider(key: try credential(), model: testedSettings.liveModel,
            speaker: .them, scenario: testedSettings.scenario, language: testedSettings.liveSpeechLanguage)
        try await LiveConnectionProbe.run(provider: provider)
        try Task.checkCancellation()
        guard revision == credentialRevision, settings.liveModel == testedSettings.liveModel else {
            throw CopilotError.message("Speech configuration changed. Test the connection again.")
        }
    }

    /// Fetches available models from Ollama (`/v1/models` or `/api/tags`) or OpenRouter (`/v1/models`).
    @discardableResult
    func refreshDiscoveredAnalysisModels() async throws -> [String] {
        let service = settings.reasoningService
        guard service.supportsModelDiscovery, let baseURL = settings.presetConnection?.baseURL else { return [] }
        discoveringAnalysisModels = true
        modelDiscoveryError = nil
        defer { discoveringAnalysisModels = false }
        do {
            let models: [String]
            if isMock {
                models = AnalysisModelCatalog.models(for: service).map(\.id)
            } else {
                models = try await AnalysisModelDiscovery.fetchModels(service: service, baseURL: baseURL, key: cachedAnalysisKey)
            }
            discoveredAnalysisModels[service] = models
            if service == .ollama, let first = models.first, !models.contains(settings.analysisModel) {
                settings.selectAnalysisModel(first)
            }
            return models
        } catch {
            modelDiscoveryError = error.localizedDescription
            throw error
        }
    }

    /// Only invoked by the explicit onboarding test button; never includes user data.
    func testAnalysisConnection() async throws {
        guard !testingAnalysisConnection else { return }
        testingAnalysisConnection = true
        defer { testingAnalysisConnection = false }
        let testedSettings = settings, credentialRevision = answerCredentialRevision
        verifiedAnalysisSettings = nil
        analysisTestFailure = nil
        do {
            if settings.reasoningService == .ollama && !isMock {
                let installed = try await refreshDiscoveredAnalysisModels()
                if settings.analysisModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = installed.first {
                    settings.selectAnalysisModel(first)
                }
            }
            let provider: any ReasoningProvider = isMock ? (mockReasoning ?? MockReasoningProvider()) :
                try ReasoningProviderFactory.make(settings: settings, liveKey: answerLiveKey, analysisKey: cachedAnalysisKey)
            try await AnalysisConnectionProbe.run(provider: provider)
            try Task.checkCancellation()
            guard credentialRevision == answerCredentialRevision else { return }
            verifiedCredentialRevision = credentialRevision
            verifiedAnalysisSettings = settings
        } catch {
            if !Task.isCancelled {
                failedAnalysisSettings = testedSettings
                failedCredentialRevision = credentialRevision
                analysisTestFailure = .classify(error)
            }
            throw error
        }
    }

    func onboardingAnswer(_ question: String) throws -> AsyncThrowingStream<String, Error> {
        guard question.count <= 8000 else { throw CopilotError.message("Keep a manual question under 8,000 characters.") }
        let provider: any ReasoningProvider = isMock ? (mockReasoning ?? MockReasoningProvider()) :
            try ReasoningProviderFactory.make(settings: settings, liveKey: answerLiveKey, analysisKey: cachedAnalysisKey)
        let request = AnswerRequest(query: RetrievalQuery.formulate(question: question, context: "", previousQuestion: nil),
                                    conversation: "", scenario: settings.scenario, sources: [], mode: .reply,
                                    knowledgeMode: settings.knowledgeMode, answerLanguage: settings.answerLanguage)
        return provider.stream(request)
    }
    func removeCredential(analysis: Bool, place: OpenAIKeySlot = .speech) async throws {
        guard !isMock || credentialRemover != nil else { return }
        let reference = analysis ? try settings.analysisCredentialReference() : place.reference
        if let credentialRemover { try await credentialRemover(reference) }
        else { try await CredentialVault.shared.remove(reference) }
        answerCredentialRevision = UUID()
        if let slot = OpenAIKeySlot.allCases.first(where: { $0.reference == reference }) {
            adoptOpenAIKey(nil, in: slot)
        } else if (try? settings.analysisCredentialReference()) == reference {
            analysisCredentialRevision = UUID(); isCheckingAnalysisKey = false
            cachedAnalysisKey = nil; hasAnalysisKey = false
            if !isMock { refreshAnalysisKeyState() }
        }
        if translation.enabled, translationCredentialReference == reference {
            translation.stop()
            translationCredentialReference = nil
        }
    }
    private func runStartupCheckIfRequested(key: String) {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--verify-live"), !startupCheckStarted, !isShuttingDown else { return }
        startupCheckStarted = true
        var audioURL: URL?
        if let i = arguments.firstIndex(of: "--audio") {
            guard arguments.indices.contains(i + 1) else { statusMessage = "Live check needs a synthetic audio path after --audio."; return }
            audioURL = URL(fileURLWithPath: arguments[i + 1])
        }
        startupCheckTask = Task {
            isTransitioning = true
            defer { isTransitioning = false }
            statusMessage = "Running explicit Live API check — synthetic audio only"
            do {
                try await LiveSmokeCheck.run(key: key, settings: settings, audioURL: audioURL) { message in
                    self.statusMessage = message
                    DebugLog.log("api.check \(message)")
                }
            } catch {
                statusMessage = "Live API check: " + error.localizedDescription
                DebugLog.log("api.check \(statusMessage)")
            }
        }
    }
    private func credential() throws -> String {
        guard let key = cachedKey else {
            throw CopilotError.message("Credential not available yet. Unlock Keychain and use Check Keychain in Settings, or save an API key there.")
        }
        return key
    }
    func removeLocalModel(_ kind: LocalModelKind) {
        guard !isRunning, !isTransitioning, !isIndexing, !answerIsRunning else { return }
        if kind == .embedding {
            retrievalPreparationTask?.cancel()
            localEmbedding?.close(initiator: .modelRemoved); localEmbedding = nil
        }
        if kind == .embedding { retrievalLoadFailed = false }
        localModels.remove(kind)
    }

    private func embeddingProvider(requireReady: Bool = false) throws -> any EmbeddingProvider {
        if isMock { return mockEmbedding ?? MockEmbeddingProvider() }
        if settings.embeddingService == .local {
            if requireReady, !LocalModelKind.embedding.isInstalled(in: localModels.root) { throw CopilotError.message("Bundled Arctic model is missing or damaged.") }
            if localEmbedding == nil { localEmbedding = LocalEmbeddingProvider(directory: LocalModelKind.embedding.location(in: localModels.root)) }
            return localEmbedding!
        }
        return OpenAIEmbeddingProvider(key: cachedIndexKey ?? "", model: settings.embeddingModel)
    }
    /// Pay the one-time local load before a question arrives, only for a usable library.
    /// No ASR fragment retrieval, document re-indexing, model download or cloud call.
    private func prepareLocalRetrieval() {
        guard !isShuttingDown, settings.knowledgeMode.usesKnowledgeBase, settings.embeddingService == .local, retrievalPreparationTask == nil,
              knowledgeDocuments.contains(where: { $0.chunkCount > 0 }),
              let provider = (try? embeddingProvider(requireReady: true)) as? any LocalEmbeddingPreparing,
              knowledgeDocuments.contains(where: { $0.chunkCount > 0 && $0.embeddingModel == provider.model }),
              !provider.isPrepared else { return }
        isPreparingRetrieval = true; retrievalLoadFailed = false
        retrievalPreparationTask = Task { [weak self] in
            let started = ProcessInfo.processInfo.systemUptime
            defer { self?.isPreparingRetrieval = false; self?.retrievalPreparationTask = nil }
            do {
                try await provider.prepare()
                DebugLog.log("retrieval.prepare ready elapsed_ms=\(Int((ProcessInfo.processInfo.systemUptime - started) * 1000))")
            } catch {
                self?.retrievalLoadFailed = !Task.isCancelled
                // Retrieval retains its existing keyword fallback. Do not interrupt listening.
                DebugLog.log("retrieval.prepare \(Task.isCancelled ? "cancelled" : "failed")")
            }
        }
    }
    private func beginTransition() {
        transitionDepth += 1
        isTransitioning = true
    }
    private func endTransition() {
        transitionDepth = max(0, transitionDepth - 1)
        isTransitioning = transitionDepth > 0
    }
    func start() async {
        guard !isRunning, !isTransitioning, !isShuttingDown, !updates.installationCommitted else { return }
        beginTransition(); defer { endTransition() }
        micToggleRevision = UUID()
        activeMicToggleRevision = nil
        micToggleTask?.cancel()
        micToggleTask = nil
        if !isMock { LayaGateDiagnostics.begin() }
        layaIdleRelease?.cancel(); layaIdleRelease = nil
        recordLaya(.idle)
        if !isMock { CaptureDiagnostics.record(.listeningStart, details: .init(listeningService: settings.listeningService.rawValue, captureMode: settings.mode.rawValue, automatic: settings.automaticSuggestions)) }
        prepareLocalRetrieval()
        invalidateAutomaticTrigger(releaseRuntime: false)
        let epoch = UUID(); liveEpoch = epoch
        let saved = await saveSessionAsync()
        guard liveEpoch == epoch, !isShuttingDown else { return }
        guard saved, sessionStartedAt == nil, !hasPendingUnsavedSession else {
            statusMessage = sessions.lastError ?? "Session history could not be saved. Check available disk space and permissions."
            return
        }
        // Stop then Start continues the conversation: the transcript, context and answers stay
        // until ↻ (resetConversation) or quitting clears them.
        activeDelegations = []; speakingSources = []
        beginOrResumeSession(voice: true)
        echo.begin(sampleRate: settings.listeningService.sampleRate)
        endOwnTurn(); captureNotice = nil
        if isMock && testLiveProviderFactory == nil {
            isRunning = true; statusMessage = "MOCK listening — sample conversation"
            configureAutomaticTrigger()
            guard emitMockConversation else { return }
            let speaker: Speaker = settings.mode == .inPerson ? .room : .them
            mockTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self else { return }
                self.receive(.transcript(.init(id: UUID().uuidString, speaker: speaker, text: "What is the latency of method B?", startMS: 0, endMS: 1800, receivedAt: Date())), speaker: speaker, epoch: epoch)
                self.receive(.delegation(id: "mock-delegation", offsetMS: 1800), speaker: speaker, epoch: epoch)
            }
            return
        }
        do {
            let key = (testLiveProviderFactory == nil && settings.listeningService == .openAI) ? try credential() : ""
            if testLiveProviderFactory == nil, let kind = settings.listeningService.localModel, !kind.isInstalled(in: localModels.root) {
                throw CopilotError.message("Download the selected speech model and VAD in Services first.")
            }
            if testLiveProviderFactory == nil, settings.listeningService == .apple {
                guard AppleSpeechSupport.available else { throw CopilotError.message("Apple speech requires macOS 26 and a supported Mac and language.") }
                guard await AppleSpeechSupport.installed(settings.appleSpeechLanguage) else { throw CopilotError.message("Download the selected Apple speech language in Services first.") }
                guard liveEpoch == epoch, !isShuttingDown else { sessionStartedAt = nil; return }
            }
            systemAudio.configure(sampleRate: settings.listeningService.sampleRate)
            mic.configure(sampleRate: settings.listeningService.sampleRate)
            systemFlow.begin(sampleRate: settings.listeningService.sampleRate)
            micFlow.begin(sampleRate: settings.listeningService.sampleRate)
            flowSources = []
            statusMessage = "Starting audio capture…"
            // Acquire permissions/capture first; never leave paid sockets open after a capture failure.
            // System audio and the microphone start side by side: a cold first start of each took
            // seconds, and in sequence the waits added up.
            let wantsSystem = settings.mode == .remote, wantsMic = micEnabled || settings.mode == .inPerson
            async let systemStarted: Void = wantsSystem ? systemAudio.start(sessionID: epoch) : ()
            async let micStarted: Void = wantsMic ? mic.start(sessionID: epoch) : ()
            _ = await (systemStarted, micStarted)
            guard liveEpoch == epoch, !isShuttingDown else {
                await systemAudio.stop(); mic.stop(); sessionStartedAt = nil; return
            }
            guard systemAudio.isCapturing || mic.isCapturing else {
                statusMessage = mic.lastError ?? systemAudio.lastError ?? "No audio capture source available."
                sessionStartedAt = nil; return
            }
            // Mic-only Remote listening is degraded: say so for the whole session, not one status line.
            captureNotice = Self.captureNotice(mode: settings.mode, systemCapturing: systemAudio.isCapturing, micCapturing: mic.isCapturing)
            CaptureDiagnostics.record(.speechConnecting)
            isRunning = true
            configureAutomaticTrigger()
            if systemAudio.isCapturing { systemLive = makeLive(key: key, speaker: .them, epoch: epoch); systemLive?.connect(context: "") }
            if mic.isCapturing {
                let speaker: Speaker = settings.mode == .inPerson ? .room : .you
                micLive = makeLive(key: key, speaker: speaker, epoch: epoch); micLive?.connect(context: "")
            }
            if systemAudio.isCapturing { flowSources.append(.them) }
            if mic.isCapturing { flowSources.append(settings.mode == .inPerson ? .room : .you) }
            scheduleAudioCheck(epoch: epoch)
            statusMessage = systemAudio.lastError ?? mic.lastError ?? (settings.listeningService.isLocal ? "Loading local speech model…" : "Connecting Live…")
        } catch { statusMessage = error.localizedDescription; sessionStartedAt = nil }
    }
    /// Brings up ScreenCaptureKit and the microphone input ahead of the first Start, without
    /// capturing anything. Each manager skips it without a permission already granted.
    func prewarmCapture() {
        guard !isMock, !isRunning, !isTransitioning else { return }
        if settings.mode == .remote { systemAudio.prewarm() }
        if micEnabled || settings.mode == .inPerson { mic.prewarm() }
    }
    var activeProfessionalTerms: [String] {
        guard settings.professionalTermsEnabled else { return [] }
        return ProfessionalTerms.recognitionTerms(settings.professionalTerms,
            tokensURL: LocalModelKind.terminologySpeech.location(in: localModels.root).appendingPathComponent("tokens.txt"))
    }
    private func makeLive(key: String, speaker: Speaker, epoch: UUID) -> any LiveProvider {
        let provider: any LiveProvider
        if let factory = testLiveProviderFactory {
            provider = factory(speaker)
        } else if settings.listeningService == .apple, #available(macOS 26, *) {
            provider = AppleLiveProvider(speaker: speaker, language: settings.appleSpeechLanguage, sessionStart: sessionStartedAt ?? Date())
        } else if let kind = settings.listeningService.localModel {
            provider = LocalLiveProvider(directory: kind.location(in: localModels.root), speaker: speaker, sessionStart: sessionStartedAt ?? Date(),
                                         contextual: kind == .terminologySpeech, terms: activeProfessionalTerms, displayTerms: settings.professionalTermsEnabled ? settings.professionalTerms : [])
        } else { provider = OpenAILiveProvider(key: key, model: settings.liveModel, speaker: speaker, scenario: settings.scenario, language: settings.liveSpeechLanguage) }
        speechRuntimeService = settings.listeningService
        speechRuntimeLanguage = settings.appleSpeechLanguage
        speechRuntime = .loading
        provider.onEvent = { [weak self] event in self?.receive(event, speaker: speaker, epoch: epoch) }
        return provider
    }
    private func receive(_ event: LiveEvent, speaker: Speaker, epoch: UUID) {
        guard epoch == liveEpoch else { return }
        switch event {
        case .speechActivity(let active):
            if active, speaker == .them, ownTurn?.confirmed == true {
                transcript.preserveOwnPreview(transcript.partialYou)
            }
            if speaker == .you, echoGuardApplies { ownSpeechActivity(active) }
            else { applySpeechActivity(active, speaker: speaker) }
        case .partialTranscript(let rawText):
            let now = ProcessInfo.processInfo.systemUptime
            let text = speaker == .you && echoGuardApplies && !rawText.isEmpty
                ? (mixedReply(rawText, start: max(ownTurn?.startedAt ?? now - 8, now - 8), end: now, now: now) ?? rawText) : rawText
            // Possible speaker echo: neither shown as You nor allowed to retire the pending question.
            if speaker == .them || speaker == .room { noteFarEndText(text) }
            if speaker == .you, echoGuardApplies, !text.isEmpty, !confirmOwnTurn(text: text) { holdOwnTurn(); return }
            if speaker == .you, !text.isEmpty { lastOwnSpeechAt = Date() }
            transcript.setPartial(text, speaker: speaker)
            translation.updatePreview(text, speaker: speaker)
            if !text.isEmpty { setQuestionState(QuestionPhase.forming.rawValue); flow(for: speaker).notePartial() }
            if !text.isEmpty { submitLaya(speaker: speaker, partial: text) }
        case .transcript(var fragment):
            let priorOwn = speaker == .you && ownTurn?.confirmed == true ? transcript.partialYou : ""
            transcript.clearPartial(speaker)
            translation.updatePreview("", speaker: speaker)
            if speaker == .them { noteFarEndText(fragment.text) }
            if speaker == .you, echoGuardApplies, isSpeakerEcho(&fragment) {
                // The preview kept for a confirmed turn is the user's words; one that itself
                // repeats the far end is the same replay and is dropped with the final.
                if !repeatsRecentFarEnd(priorOwn) { transcript.preserveOwnPreview(priorOwn) }
                return
            }
            guard conversation.append(fragment) else { return }
            if speaker == .you { lastOwnSpeechAt = Date() }
            flow(for: speaker).noteTranscript()
            transcript.ingest(fragment)
            translation.update(lines: transcript.lines)
            if speaker == .you { systemLive?.appendContext("You said: " + fragment.text, delegationID: nil) }
            setQuestionState(conversation.phase.rawValue)
            if usesLaya { submitLaya(speaker: speaker) }
            else if pendingAutomatic != nil { scheduleAutomatic() }
        case .delegation(let id, _):
            guard !usesLaya, isRunning, settings.automaticSuggestions, speaker != .you, activeDelegations.insert(id).inserted else { return }
            if activeDelegations.count > 400 { activeDelegations = [id] }
            pendingAutomatic = (speaker, id, Date().addingTimeInterval(25))
            scheduleAutomatic()
        case .ready: if !isMock { CaptureDiagnostics.record(.speechReady, details: .init(speaker: speaker.rawValue, readyMS: recognition(for: speaker)?.readyMS)) }; speechRuntime = .ready; statusMessage = "Listening · \(settings.mode.rawValue)"
        case .status(let message): statusMessage = message
        case .failed(let message):
            if !isMock { CaptureDiagnostics.record(.speechFailed, details: .init(speaker: speaker.rawValue, failure: recognition(for: speaker)?.failure)) }
            speechRuntime = .failed
            layaGate.reset()
            transcript.clearPartial(speaker)
            translation.updatePreview("", speaker: speaker)
            statusMessage = message
            if isRunning, !isTransitioning {
                Task { await stop(); statusMessage = message }
            }
        case .closed(let finalized):
            if !finalized, settings.listeningService.isLocal { incompleteLocalStop = true; DebugLog.log("local.close incomplete_flush") }
            else if !finalized { DebugLog.log("live.close final_usage_unconfirmed speaker=\(speaker.rawValue)") }
            if speaker == .you { endOwnTurn() }
            speakingSources.remove(speaker)
            transcript.clearPartial(speaker)
            translation.updatePreview("", speaker: speaker)
            let isIntentionalMicMute = speaker == .you && settings.mode == .remote && (isTogglingMic || micLive == nil)
            let attachedProvider: (any LiveProvider)? = (speaker == .them ? systemLive : micLive)
            let isUnexpectedActiveClose = isRunning && !isTransitioning && !isIntentionalMicMute && attachedProvider != nil
            if speaker == .you && settings.mode == .remote {
                // Closing the microphone channel in Remote mode must not clear pending remote questions in Laya.
                if speechRuntime != .failed && systemLive == nil { speechRuntime = .idle }
                if isUnexpectedActiveClose {
                    let closedProvider = micLive
                    micLive = nil
                    mic.stop(sessionID: epoch)
                    finishAudioFlow(.you, provider: closedProvider)
                    captureNotice = Self.captureNotice(mode: settings.mode, systemCapturing: systemAudio.isCapturing, micCapturing: mic.isCapturing)
                    if systemLive == nil && !systemAudio.isCapturing {
                        let closedMessage = "Speech session was closed by the service. Start listening again to reconnect."
                        statusMessage = closedMessage
                        Task { @MainActor [weak self] in
                            guard let self, self.liveEpoch == epoch, self.isRunning else { return }
                            await self.stop()
                            self.statusMessage = closedMessage
                        }
                    } else {
                        micEnabled = false
                        statusMessage = "Microphone speech session was closed by the service. Remote audio continues; re-enable the microphone to reconnect."
                    }
                }
            } else {
                if speechRuntime != .failed { speechRuntime = .idle }
                layaGate.reset()
                configureAutomaticTrigger(prepare: false)
                if isUnexpectedActiveClose {
                    if speaker == .them { systemLive = nil } else { micLive = nil }
                    finishAudioFlow(speaker, provider: attachedProvider)
                    let closedMessage = "Speech session was closed by the service. Start listening again to reconnect."
                    statusMessage = closedMessage
                    Task { @MainActor [weak self] in
                        guard let self, self.liveEpoch == epoch, self.isRunning else { return }
                        await self.stop()
                        self.statusMessage = closedMessage
                    }
                }
            }
        }
    }
    private func applySpeechActivity(_ active: Bool, speaker: Speaker) {
        if usesLaya, isRunning { recordLaya(speaker == .you ? (active ? .ownSpeechStarted : .ownSpeechEnded) : (active ? .otherSpeechStarted : .otherSpeechEnded)) }
        if active { flow(for: speaker).speechStarted() }
        if active { speakingSources.insert(speaker); if pendingAutomatic?.speaker == speaker { questionTask?.cancel() } }
        else { speakingSources.remove(speaker); if pendingAutomatic != nil { scheduleAutomatic() } }
        if usesLaya, isRunning { layaGate.setSpeaking(active, speaker: speaker) }
        if !active {
            drainQuestions()
        }
    }
    /// Remote mode with a far-end reference: speakers can replay the other side into the microphone.
    private var echoGuardApplies: Bool { settings.mode == .remote && (isMock || systemAudio.isCapturing) }
    /// VAD and ASR report speech 0.3–0.6 s after its acoustic onset; include that lead-in as evidence.
    private static let ownTurnLeadIn: TimeInterval = 0.6
    /// System audio arrives up to ~0.2 s after the microphone; the window covers that plus evidence.
    private static let ownTurnWindow: TimeInterval = 1.2
    private func ownSpeechActivity(_ active: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if active {
            if ownTurn?.speaking != true { ownTurn = OwnTurn(startedAt: now - Self.ownTurnLeadIn, speaking: true) }
            if !confirmOwnTurn() { holdOwnTurn() }
        } else {
            ownTurnCheck?.cancel(); ownTurnCheck = nil
            guard var turn = ownTurn, turn.speaking else { return }
            turn.speaking = false; turn.endedAt = now; ownTurn = turn
            // Only speech that was ever accepted as the user's ends as the user's.
            if turn.confirmed { applySpeechActivity(false, speaker: .you) }
        }
    }
    private enum MicEvidence { case own, echo, unknown }
    /// Text can support replay only with acoustic echo evidence or a recently learned path.
    /// Otherwise an independent voice repeating the same words remains uncertain and its final
    /// is retained. Distinct short interruptions can confirm an otherwise uncertain turn.
    /// Finals prefer acoustic own evidence; previews additionally guard against replay bursts.
    private func micEvidence(text: String?, from start: TimeInterval, to end: TimeInterval? = nil, now: TimeInterval, final: Bool) -> MicEvidence {
        let assessment = echo.assess(from: start, to: end ?? now, now: now)
        let recent = farEndTexts.filter { $0.at >= start - 1 }.map(\.text)
        let repeatsFarEnd = text.flatMap { EchoText.similarity($0, to: recent) }.map { $0 >= EchoText.echoSimilarity } ?? false
        // While the far end is audible, words that repeat it are replay: a few frames louder than
        // the predicted replay (a longer room tail, noise) must not promote a replayed question to
        // the user's speech. Only a final whose audio is clearly the user's (for example quoting the
        // far end after it stopped) is kept.
        if assessment.systemActive, repeatsFarEnd, assessment.isEcho || assessment.echoPathKnown {
            // Kept only on evidence replay cannot produce: clearly louder than any replay, or
            // sustained speech while the far end was silent.
            if final, assessment.isStronglyOwn, assessment.reliableOwnMS >= EchoMonitor.ownEvidenceMS { return .own }
            if final { echo.note { $0.textEchoFinals += 1 } }
            return .echo
        }
        // Before an echo path is learned (start of a session, no echo yet measured) the audio can
        // show neither replay nor the user. A long final that repeats the far end's recent words
        // with not one frame of the user's own voice is replay (hardware report: similarity 0.76,
        // own 0 ms, kept as You). Short finals ("好的", "OK") and any own-voice evidence keep it.
        if final, let text, !assessment.referenceAbsent, assessment.ownMS == 0,
           EchoText.tokens(text).count >= EchoText.minimumOwnTokens,
           let similarity = EchoText.similarity(text, to: recent), similarity >= EchoText.unsupportedEchoSimilarity {
            echo.note { $0.textEchoFinals += 1 }
            return .echo
        }
        if assessment.isOwn { return .own }
        guard assessment.systemActive else { return assessment.isEcho ? .echo : .unknown }
        if assessment.isEcho { return .echo }
        // Long previews allow a three-token ASR lag. Short, distinct interruptions
        // must not wait for nine tokens; acoustic echo evidence above still takes precedence.
        // Different words alone are not enough: two recognizers can transcribe one replay quite
        // differently (mixed languages, homophones). The audio must not lean towards replay, and
        // once speaker echo is known in this room it must show some of the user's own voice.
        // Headphones (no echo, undecided frames) still confirm on words.
        if let text, !final, now - start >= Self.ownTurnLeadIn + 0.4,
           assessment.echoMS <= assessment.ownMS, !assessment.echoPathKnown || assessment.ownMS > 0 {
            let tokens = EchoText.tokens(text)
            if tokens.count >= 2,
               let similarity = EchoText.similarity(tokens.count >= EchoText.minimumOwnTokens + 3 ? tokens.dropLast(3).joined(separator: " ") : text, to: recent), similarity <= EchoText.ownSimilarity {
                echo.note { $0.textOwnConfirms += 1 }
                return .own
            }
        }
        return .unknown
    }
    private func repeatsRecentFarEnd(_ text: String) -> Bool {
        guard EchoText.tokens(text).count >= EchoText.minimumOwnTokens else { return false }
        return (EchoText.similarity(text, to: farEndTexts.map(\.text)) ?? 0) >= EchoText.unsupportedEchoSimilarity
    }
    private func noteFarEndText(_ text: String) {
        guard echoGuardApplies, !text.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        farEndTexts.append((now, text))
        farEndTexts.removeAll { now - $0.at > 12 }
        if farEndTexts.count > 64 { farEndTexts.removeFirst(farEndTexts.count - 64) }
    }
    /// Accepts the current microphone turn as the user's own speech once the evidence shows it.
    /// Real barge-in is promoted here, mid-utterance.
    @discardableResult private func confirmOwnTurn(text: String? = nil) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let existing = ownTurn, !existing.speaking, let endedAt = existing.endedAt, now - endedAt > Self.ownTurnStaleSeconds {
            ownTurn = nil
        }
        var turn = ownTurn ?? OwnTurn(startedAt: now - Self.ownTurnLeadIn, speaking: false)
        if let text { turn.text = text }
        // Confirmation belongs to the evidence window, not the entire VAD turn. A
        // continuous turn can change from the user's voice back to speaker replay.
        if turn.confirmed {
            let evidence = micEvidence(text: turn.text, from: max(turn.startedAt, now - Self.ownTurnWindow), now: now, final: false)
            if evidence != .echo { ownTurn = turn; return true }
            transcript.preserveOwnPreview(transcript.partialYou)
            turn.confirmed = false; turn.held = false
            transcript.clearPartial(.you)
            translation.updatePreview("", speaker: .you)
            if turn.speaking { applySpeechActivity(false, speaker: .you) }
        }
        // Recent evidence only: barge-in late in a long replay must not be outweighed by the replay.
        guard micEvidence(text: turn.text, from: max(turn.startedAt, now - Self.ownTurnWindow), now: now, final: false) == .own else {
            ownTurn = turn; return false
        }
        turn.confirmed = true; ownTurn = turn
        ownTurnCheck?.cancel(); ownTurnCheck = nil
        if turn.held {
            let waited = Int((now - turn.startedAt - Self.ownTurnLeadIn) * 1000)
            echo.note { $0.confirmedTurns += 1; $0.confirmMSMax = max($0.confirmMSMax, waited) }
        }
        if turn.speaking { applySpeechActivity(true, speaker: .you) }
        return true
    }
    private func holdOwnTurn() {
        guard var turn = ownTurn, !turn.confirmed else { return }
        if !turn.held {
            turn.held = true; ownTurn = turn
            echo.note { $0.heldTurns += 1 }
            if usesLaya, isRunning { recordLaya(.echoHeld) }
        }
        guard turn.speaking else { return }
        ownTurnCheck?.cancel()
        let epoch = liveEpoch
        ownTurnCheck = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, let self, self.liveEpoch == epoch,
                      self.ownTurn?.speaking == true, self.ownTurn?.confirmed == false else { return }
                if self.confirmOwnTurn() { return }
            }
        }
    }
    /// Every final is judged on its own audio, even in a turn already accepted as the user's: one
    /// turn can hold a replayed question and then the user's reply, and accepting the reply must not
    /// keep the replay. Discarded only as replay (see `micEvidence`); unclear evidence keeps it.
    private func mixedReply(_ text: String, start: TimeInterval, end: TimeInterval, now: TimeInterval) -> String? {
        guard !farEndTexts.isEmpty, text.utf8.count >= 24, text.unicodeScalars.drop(while: { $0.properties.isWhitespace }).first.map({ (0x3400...0x9fff).contains($0.value) }) == true else { return nil }
        return EchoText.mixedReply(text, references: farEndTexts.filter { $0.at >= start - 1 && $0.at <= end + 1 }.map(\.text),
                                   assessment: echo.assess(from: start, to: end, now: now))
    }
    private func isSpeakerEcho(_ fragment: inout TranscriptFragment) -> Bool {
        let confirmed = ownTurn?.confirmed == true
        defer { if ownTurn?.speaking != true { ownTurn = nil } }
        let now = ProcessInfo.processInfo.systemUptime
        let duration = Double(max(0, fragment.endMS - fragment.startMS)) / 1000
        // Fallback: reach back over the utterance, its lead-in, the endpoint silence and the
        // later-arriving system audio.
        var start = now - duration - 1.8, end = now
        if let session = sessionStartedAt {
            // Provider segment times are on the session clock (connect offset plus captured audio).
            let base = now - Date().timeIntervalSince(session)
            let segmentStart = base + Double(fragment.startMS) / 1000, segmentEnd = base + Double(fragment.endMS) / 1000
            if segmentEnd <= now + 0.5, segmentStart >= now - 8 { start = segmentStart - 0.3; end = min(now, segmentEnd + 0.3) }
        }
        if let reply = mixedReply(fragment.text, start: start, end: end, now: now) {
            fragment = .init(id: fragment.id, speaker: fragment.speaker, text: " " + reply, startMS: fragment.startMS,
                             endMS: fragment.endMS, receivedAt: fragment.receivedAt)
            return false
        }
        let evidence = micEvidence(text: fragment.text, from: start, to: end, now: now, final: true)
        logMicFinal(evidence, text: fragment.text, from: start, to: end, now: now, confirmed: confirmed)
        switch evidence {
        case .echo:
            echo.note { $0.ignoredFinals += 1; if confirmed { $0.confirmedTurnEchoFinals += 1 } }
            if usesLaya, isRunning { recordLaya(.echoIgnored) }
            DebugLog.log("echo.final ignored confirmed_turn=\(confirmed)")
            return true
        case .unknown:
            if !confirmed { echo.note { $0.unclearFinals += 1 } }
            return false
        case .own:
            return false
        }
    }
    /// Numbers only, never transcript text: why a microphone final was kept or dropped.
    private func logMicFinal(_ evidence: MicEvidence, text: String, from start: TimeInterval, to end: TimeInterval,
                             now: TimeInterval, confirmed: Bool) {
        let a = echo.assess(from: start, to: end, now: now)
        let similarity = EchoText.similarity(text, to: farEndTexts.filter { $0.at >= start - 1 }.map(\.text))
        let verdict: String
        switch evidence { case .echo: verdict = "echo"; case .own: verdict = "own"; case .unknown: verdict = "unclear" }
        DebugLog.log("echo.mic_final verdict=\(verdict) confirmed_turn=\(confirmed) echo_ms=\(a.echoMS) own_ms=\(a.ownMS)"
                     + " clear_ms=\(a.clearOwnMS) silent_ms=\(a.silentOwnMS) unclear_ms=\(a.unclearMS)"
                     + " path=\(a.echoPathKnown) far_active=\(a.systemActive)"
                     + " similarity=\(similarity.map { String(format: "%.2f", $0) } ?? "none") seconds=\(String(format: "%.1f", end - start))")
    }
    private func endOwnTurn() { ownTurnCheck?.cancel(); ownTurnCheck = nil; ownTurn = nil; farEndTexts = [] }
    private func flow(for speaker: Speaker) -> AudioFlowMonitor { speaker == .them ? systemFlow : micFlow }
    private func recognition(for speaker: Speaker) -> RecognitionStats? {
        ((speaker == .them ? systemLive : micLive) as? RecognitionStatsReporting)?.recognitionStats
    }
    private func recordAudioFlow(_ stage: CaptureDiagnostics.Stage, speaker: Speaker, provider: (any LiveProvider)?) {
        guard !isMock else { return }
        CaptureDiagnostics.record(stage, details: CaptureDiagnostics.audioDetails(flow(for: speaker).snapshot(), speaker: speaker.rawValue,
                                                                                    recognition: (provider as? RecognitionStatsReporting)?.recognitionStats,
                                                                                    echo: speaker == .you && settings.mode == .remote ? echo.snapshot : nil))
    }
    private func finishAudioFlow(_ speaker: Speaker, provider: (any LiveProvider)?) {
        guard let index = flowSources.firstIndex(of: speaker) else { return }
        flowSources.remove(at: index)
        recordAudioFlow(.audioSummary, speaker: speaker, provider: provider)
    }
    /// One early, content-free check per session. A working microphone always delivers some
    /// noise floor; nothing at all, or exact digital zeros, points at the device or a mute.
    /// System audio is legitimately silent when nothing plays, so it is only recorded.
    private func scheduleAudioCheck(epoch: UUID) {
        audioCheckTask?.cancel()
        audioCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, let self, self.liveEpoch == epoch, self.isRunning else { return }
            for speaker in self.flowSources {
                self.recordAudioFlow(.audioCheck, speaker: speaker, provider: speaker == .them ? self.systemLive : self.micLive)
            }
            guard self.mic.isCapturing, let hint = Self.microphoneHint(self.micFlow.snapshot().verdict) else { return }
            DebugLog.log("audio.check mic_verdict=\(self.micFlow.snapshot().verdict.rawValue)")
            self.statusMessage = hint
        }
    }
    static func microphoneHint(_ verdict: AudioFlowMonitor.Verdict) -> String? {
        switch verdict {
        case .noAudio: return "Microphone started but no audio has arrived. Stop/start listening; if it persists, check System Settings → Sound → Input."
        case .digitalSilence: return "Microphone input is completely silent. Check the selected input device, any hardware mute switch and System Settings → Sound → Input."
        case .audioWithoutText, .recognized: return nil
        }
    }
    private func scheduleAutomatic() {
        questionTask?.cancel()
        guard !usesLaya else { pendingAutomatic = nil; return }
        let epoch = liveEpoch
        questionTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self, self.liveEpoch == epoch, self.isRunning,
                  !self.usesLaya, self.settings.automaticSuggestions, let pending = self.pendingAutomatic else { return }
            if Date() > pending.deadline { self.pendingAutomatic = nil; return }
            if self.speakingSources.contains(pending.speaker) { self.questionState = QuestionPhase.forming.rawValue; return }
            guard let question = self.conversation.candidate(speaker: pending.speaker, now: Date(), cooldown: 0) else {
                self.questionState = self.conversation.phase.rawValue
                if self.conversation.phase == .duplicate || self.conversation.phase == .answered { self.pendingAutomatic = nil }
                else { self.scheduleAutomatic() }
                return
            }
            self.pendingAutomatic = nil
            self.request(query: question, mode: .reply, speaker: pending.speaker, delegationID: pending.id, automatic: true)
        }
    }
    private func setQuestionState(_ next: String) {
        if questionState != next { questionState = next }
    }
    /// Awaits a background task up to `seconds`, returning `true` if it timed out.
    private func awaitBounded(_ task: Task<Void, Never>?, seconds: TimeInterval) async -> Bool {
        guard let task else { return false }
        let timeoutNS = UInt64(max(0.05, seconds) * 1_000_000_000)
        return await withCheckedContinuation { cont in
            var resumed = false
            Task { @MainActor in
                await task.value
                guard !resumed else { return }
                resumed = true
                cont.resume(returning: false)
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: timeoutNS)
                guard !resumed else { return }
                resumed = true
                task.cancel()
                cont.resume(returning: true)
            }
        }
    }
    private func disconnectProvidersBounded(_ a: (any LiveProvider)?, _ b: (any LiveProvider)?, seconds: TimeInterval = 18) async -> Bool {
        guard a != nil || b != nil else { return false }
        let task = Task { @MainActor in
            async let closeA: Void = a?.disconnect() ?? ()
            async let closeB: Void = b?.disconnect() ?? ()
            _ = await (closeA, closeB)
        }
        return await awaitBounded(task, seconds: seconds)
    }
    func shutdown() async {
        // Flip shutdown first so no await window can re-enter start(), toggleMic(), onboarding verification, or indexing.
        isShuttingDown = true
        micToggleRevision = UUID()
        activeMicToggleRevision = nil
        micToggleTask?.cancel()
        layaPartialTask?.cancel(); layaPartialTask = nil; pendingLayaPartial = nil
        knowledgeTask?.cancel()
        for task in knowledgeDeleteTasks.values { task.cancel() }
        for task in namingTasks.values { task.cancel() }
        namingTasks.removeAll(); namingGenerations.removeAll()
        speechVerificationTask?.cancel()
        if await awaitBounded(speechVerificationTask, seconds: 2), !isMock {
            CaptureDiagnostics.record(.shutdownStage, details: .init(lifecyclePhase: .verificationWait, timedOut: true))
        }
        translation.stop()
        translationCredentialReference = nil
        embeddingVerificationTask?.cancel()
        if await awaitBounded(embeddingVerificationTask, seconds: 2), !isMock {
            CaptureDiagnostics.record(.shutdownStage, details: .init(lifecyclePhase: .verificationWait, timedOut: true))
        }
        retrievalPreparationTask?.cancel()
        if await awaitBounded(retrievalPreparationTask, seconds: 2.5), !isMock {
            CaptureDiagnostics.record(.shutdownStage, details: .init(lifecyclePhase: .retrievalWait, timedOut: true))
        }
        cancelAnswer()
        startupCheckTask?.cancel()
        _ = await awaitBounded(startupCheckTask, seconds: 2)
        _ = await awaitBounded(micToggleTask, seconds: min(1.5, shutdownSubsystemTimeoutSeconds))
        micToggleTask = nil
        await stop(force: true)
        localEmbedding?.close(initiator: .shutdown); localEmbedding = nil
        let subsystemLimit = max(0.05, shutdownSubsystemTimeoutSeconds)
        _ = await awaitBounded(knowledgeTask, seconds: subsystemLimit)
        knowledgeTask = nil
        let localModelsTask = Task<Void, Never> { @MainActor [weak self] in if let self { await self.localModels.shutdown() } }
        _ = await awaitBounded(localModelsTask, seconds: subsystemLimit)
        let appleSpeechTask = Task<Void, Never> { @MainActor [weak self] in if let self { await self.appleSpeech.shutdown() } }
        _ = await awaitBounded(appleSpeechTask, seconds: subsystemLimit)
        let layaTask = Task<Void, Never> { @MainActor [weak self] in if let self { await self.laya.shutdown() } }
        _ = await awaitBounded(layaTask, seconds: subsystemLimit)
        await sessions.flush(timeout: subsystemLimit)
        await knowledge?.close()
        if !isMock { CaptureDiagnostics.record(.shutdownStage, details: .init(lifecyclePhase: .complete, timedOut: false)) }
    }
    func stop(force: Bool = false) async {
        guard force || !isTransitioning else { return }
        if !isMock { CaptureDiagnostics.record(.listeningStop) }
        beginTransition(); defer { endTransition() }
        micToggleRevision = UUID()
        activeMicToggleRevision = nil
        micToggleTask?.cancel()
        micToggleTask = nil
        layaPartialTask?.cancel(); layaPartialTask = nil; pendingLayaPartial = nil
        incompleteLocalStop = false
        isRunning = false
        invalidateAutomaticTrigger(releaseRuntime: !layaSelected)
        scheduleLayaIdleRelease()
        speakingSources = []
        questionTask?.cancel(); pendingAutomatic = nil; mockTask?.cancel(); audioCheckTask?.cancel()
        endOwnTurn(); captureNotice = nil
        await systemAudio.stop(); mic.stop()
        let a = systemLive, b = micLive; systemLive = nil; micLive = nil
        let disconnectTimedOut = await disconnectProvidersBounded(a, b)
        if disconnectTimedOut {
            incompleteLocalStop = true
            if !isMock { CaptureDiagnostics.record(.stopStage, details: .init(lifecyclePhase: .disconnectProviders, timedOut: true)) }
        }
        // After the final flush, so finals produced by Stop are counted.
        for speaker in flowSources { finishAudioFlow(speaker, provider: speaker == .them ? a : b) }
        liveEpoch = UUID()
        let saved = await saveSessionAsync()
        if !isMock { CaptureDiagnostics.record(.stopStage, details: .init(lifecyclePhase: .complete, timedOut: disconnectTimedOut)) }
        if !saved {
            statusMessage = sessions.lastError ?? "Session history could not be saved. Check available disk space and permissions."
        } else if let draftWarning = sessions.lastDraftWarning {
            statusMessage = draftWarning
        } else {
            statusMessage = incompleteLocalStop ? "Listening stopped. The final local speech segment could not be completed." : "Listening stopped — manual questions remain available"
        }
    }
    /// Discard this session, including provider-side speech context and late buffered finals.
    /// Listening continues with fresh providers if it was active before the reset.
    func resetConversation() async {
        guard !isTransitioning, !isShuttingDown else { return }
        beginTransition()
        defer { endTransition() }
        let resume = isRunning
        // Finish and archive stable/final ASR before clearing the visible conversation.
        let saved: Bool
        if resume {
            await stop(force: true)
            saved = sessionStartedAt == nil && !hasPendingUnsavedSession
        } else {
            saved = await saveSessionAsync()
        }
        guard !isShuttingDown else { return }
        guard saved, sessionStartedAt == nil, !hasPendingUnsavedSession else {
            statusMessage = sessions.lastError ?? "Session history could not be saved. Check available disk space and permissions."
            return
        }
        micToggleRevision = UUID()
        activeMicToggleRevision = nil
        micToggleTask?.cancel()
        micToggleTask = nil
        liveEpoch = UUID() // Invalidate old callbacks BEFORE disconnect can flush a final segment.
        invalidateAutomaticTrigger(releaseRuntime: !layaSelected)
        cancelAnswer(); answerTask = nil
        questionTask?.cancel(); questionTask = nil; pendingAutomatic = nil
        mockTask?.cancel(); mockTask = nil
        sessionStartedAt = nil // The completed round was archived above.
        isRunning = false
        translation.resetSession(); conversation.reset(); transcript.clear(); suggestion.reset(); answers.removeAll(); selectedAnswerID = nil; supersededAnswerIDs = []; mergedAnswerIDs = []; questionTurn = nil; lastOwnSpeechAt = nil
        resumableSession = nil // ↻ ends the session; the next Start opens a new one.
        activeDelegations = []; speakingSources = []
        questionState = QuestionPhase.listening.rawValue
        settings.overlayAutoHeight = true
        conversationGeneration = UUID()
        statusMessage = "Ready — type a question or start listening"
        let a = systemLive, b = micLive; systemLive = nil; micLive = nil
        await systemAudio.stop(); mic.stop()
        _ = await disconnectProvidersBounded(a, b)
        if resume && !isShuttingDown {
            endTransition()
            await start()
            beginTransition()
        }
    }
    private func archiveAnswer(_ record: AnswerRecord) -> SessionAnswer {
        let store = record.store
        return SessionAnswer(id: record.id, questionID: record.questionID, automatic: record.automatic,
                             createdAt: record.createdAt, answeredAt: store.answeredAt, completedAt: store.completedAt,
                             question: store.question, text: store.text, state: store.state.rawValue,
                             warning: store.warning, error: store.error, sources: store.citedSources.map { citation in
            let chunk = citation.source.chunk
            return SessionCitation(index: citation.index, documentID: chunk.documentID, documentName: chunk.documentName,
                                   page: chunk.page, ordinal: chunk.ordinal, excerpt: chunk.text)
        }, sourceFragmentID: record.sourceFragmentID)
    }
    private func buildSessionSnapshot() -> PendingSessionSnapshot? {
        guard let started = sessionStartedAt else { return nil }
        let savedAnswers = answers.filter { sessionAnswerIDs.contains($0.id) }.map(archiveAnswer)
        let lines = transcript.archiveSnapshot(since: started)
        guard !lines.isEmpty || !savedAnswers.isEmpty else { return nil }
        let fragments = transcript.fragmentRevisions.filter { $0.receivedAt >= started }
        return PendingSessionSnapshot(id: sessionArchiveID, startedAt: started, endedAt: Date(),
                                      lines: lines, fragments: fragments, answers: savedAnswers, wasVoice: sessionWasVoice)
    }

    private func handleSessionSaveResult(_ result: SessionStore.SaveResult?, snapshot: PendingSessionSnapshot) -> Bool {
        guard let result else {
            resumableSession = nil
            sessionArchiveID = UUID(); hasPendingUnsavedSession = false
            sessionStartedAt = nil; sessionWasVoice = false; sessionAnswerIDs = []
            return true
        }
        switch result.outcome {
        case .saved, .savedWithoutDraft:
            for answer in snapshot.answers { archivedAnswerSessions[answer.id] = result.record.id }
            resumableSession = (result.record.id, snapshot.startedAt, snapshot.wasVoice, sessionAnswerIDs)
            // A continued session is named again with its new content, unless the user renamed it.
            if snapshot.wasVoice && !isMock && !isShuttingDown && !result.record.namingInput.isEmpty && result.record.namingState != "manual" {
                nameSession(result.record)
            }
            sessionArchiveID = UUID(); hasPendingUnsavedSession = false
            sessionStartedAt = nil; sessionWasVoice = false; sessionAnswerIDs = []
            if let warning = result.outcome.draftWarning { statusMessage = warning }
            return true
        case .failed(let message):
            hasPendingUnsavedSession = true
            statusMessage = message
            return false
        }
    }

    /// Saves the active (or previously failed) session snapshot off the main thread and awaits
    /// JSON durability before clearing in-memory session state. Returns `true` when empty or
    /// JSON persisted (including when only the optional TXT draft failed).
    @discardableResult
    func saveSessionAsync() async -> Bool {
        if let sessionSaveTask { return await sessionSaveTask.value }
        guard var snapshot = buildSessionSnapshot() else {
            sessionStartedAt = nil; sessionWasVoice = false; sessionAnswerIDs = []
            return true
        }
        let task = Task { @MainActor in
            defer { sessionSaveTask = nil }
            while true {
                let result = await sessions.saveSnapshotConfirmed(
                    id: snapshot.id, lines: snapshot.lines, startedAt: snapshot.startedAt,
                    endedAt: snapshot.endedAt, fragments: snapshot.fragments, answers: snapshot.answers
                )
                guard sessionArchiveID == snapshot.id else { return true }
                // An answer can finish while the archive is being written. Persist its
                // latest state under the same ID before clearing the live conversation.
                if let result, case .failed = result.outcome {
                    return handleSessionSaveResult(result, snapshot: snapshot)
                }
                if let latest = buildSessionSnapshot(),
                   latest.answers != snapshot.answers || latest.lines != snapshot.lines || latest.fragments != snapshot.fragments {
                    snapshot = latest
                    continue
                }
                return handleSessionSaveResult(result, snapshot: snapshot)
            }
        }
        sessionSaveTask = task
        return await task.value
    }

    @discardableResult
    func retrySaveSession() async -> Bool {
        await saveSessionAsync()
    }

    /// Synchronous save path reserved for `applicationWillTerminate` fallback.
    func saveSession() {
        if let snapshot = buildSessionSnapshot() {
            let result = sessions.saveSnapshotSync(
                id: snapshot.id, lines: snapshot.lines, startedAt: snapshot.startedAt,
                endedAt: snapshot.endedAt, fragments: snapshot.fragments, answers: snapshot.answers
            )
            _ = handleSessionSaveResult(result, snapshot: snapshot)
            return
        }
        guard sessionStartedAt != nil else { return }
        sessionArchiveID = UUID(); hasPendingUnsavedSession = false
        sessionStartedAt = nil; sessionWasVoice = false; sessionAnswerIDs = []
    }
    func renameSession(_ id: UUID, title: String) {
        guard SessionNaming.clean(title) != nil else { return }
        namingGenerations[id] = nil
        namingTasks.removeValue(forKey: id)?.cancel()
        sessions.rename(id, title: title)
    }
    func regenerateSessionTitle(_ id: UUID) {
        guard let record = sessions.sessions.first(where: { $0.id == id }),
              !record.namingInput.isEmpty else { return }
        nameSession(record)
    }
    /// Short utility requests (translation, session titles) do not need the answer's thinking
    /// level: turn it off where the model allows, else use its lowest level.
    nonisolated static func lightweightThinking(_ settings: AppSettings) -> AppSettings {
        var copy = settings
        let modes = AnalysisModelCatalog.models(for: settings.reasoningService).first { $0.id == settings.analysisModel }?.modes ?? []
        copy.analysisThinking = modes.contains(.disabled) ? .disabled : (modes.contains(.low) ? .low : .modelDefault)
        return copy
    }
    private func nameSession(_ record: SessionRecord) {
        guard namingTasks[record.id] == nil else { return }
        guard sessions.update(record.id, change: { $0.namingState = "pending" }) else { return }
        let generation = UUID()
        namingGenerations[record.id] = generation
        // A title needs no deliberation; hidden thinking would also eat the title's token cap.
        let settings = Self.lightweightThinking(settings), liveKey = answerLiveKey, analysisKey = cachedAnalysisKey
        namingTasks[record.id] = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.namingGenerations[record.id] == generation {
                    self.namingTasks[record.id] = nil; self.namingGenerations[record.id] = nil
                }
            }
            do {
                let provider = try ReasoningProviderFactory.make(settings: settings, liveKey: liveKey, analysisKey: analysisKey)
                let title = try await SessionNaming.generate(for: record, provider: provider)
                try Task.checkCancellation()
                guard self.namingGenerations[record.id] == generation else { return }
                self.sessions.update(record.id) { $0.generatedTitle = title; $0.namingState = "named" }
            } catch {
                guard self.namingGenerations[record.id] == generation else { return }
                self.sessions.update(record.id) { $0.namingState = "failed" }
            }
        }
    }
    func toggle() async { if isRunning { await stop() } else { await start() } }
    func toggleMic() {
        guard !isShuttingDown, !isTransitioning else { return }
        guard settings.mode == .remote else { statusMessage = "Room mode uses the microphone. Stop listening to disable it."; return }
        micEnabled.toggle()
        guard isRunning, !isMock || testLiveProviderFactory != nil else { return }
        let wantMic = micEnabled
        let epoch = liveEpoch
        let revision = UUID()
        micToggleRevision = revision
        let previousToggle = micToggleTask
        micToggleTask = Task { [weak self] in
            // Serialize rapid Unmute -> Mute -> Unmute transitions so providers never overlap or leak.
            await previousToggle?.value
            guard let self else { return }
            guard self.micToggleRevision == revision else { return }
            self.activeMicToggleRevision = revision
            defer {
                if self.activeMicToggleRevision == revision {
                    self.activeMicToggleRevision = nil
                }
                if self.micToggleRevision == revision {
                    self.micToggleTask = nil
                }
            }
            guard self.liveEpoch == epoch, self.isRunning, !self.isShuttingDown else {
                self.mic.stop(sessionID: epoch)
                return
            }
            if wantMic {
                guard self.micEnabled else { return }
                do {
                    let key = (self.testLiveProviderFactory == nil && self.settings.listeningService == .openAI) ? try self.credential() : ""
                    self.micFlow.begin(sampleRate: self.settings.listeningService.sampleRate)
                    await self.mic.start(sessionID: epoch)
                    guard self.mic.isCapturing, self.liveEpoch == epoch, self.isRunning, !self.isShuttingDown,
                          self.micEnabled, self.micToggleRevision == revision else {
                        if !self.isRunning || self.isShuttingDown || !self.micEnabled || self.liveEpoch != epoch {
                            self.mic.stop(sessionID: epoch)
                        }
                        return
                    }
                    let oldProvider = self.micLive
                    self.micLive = nil
                    if let oldProvider { await oldProvider.disconnect() }
                    guard self.liveEpoch == epoch, self.isRunning, !self.isShuttingDown,
                          self.micEnabled, self.micToggleRevision == revision else {
                        if !self.isRunning || self.isShuttingDown || !self.micEnabled || self.liveEpoch != epoch {
                            self.mic.stop(sessionID: epoch)
                        }
                        return
                    }
                    self.micLive = self.makeLive(key: key, speaker: .you, epoch: epoch)
                    self.micLive?.connect(context: self.conversation.context())
                    if !self.flowSources.contains(.you) { self.flowSources.append(.you) }
                    self.captureNotice = Self.captureNotice(mode: self.settings.mode, systemCapturing: self.systemAudio.isCapturing, micCapturing: self.mic.isCapturing)
                } catch { self.statusMessage = error.localizedDescription }
            } else {
                self.mic.stop(sessionID: epoch)
                guard self.liveEpoch == epoch else { return }
                self.speakingSources.remove(.you)
                self.endOwnTurn()
                let previous = self.micLive
                self.micLive = nil
                await previous?.disconnect()
                guard self.liveEpoch == epoch else { return }
                self.finishAudioFlow(.you, provider: previous)
                self.captureNotice = Self.captureNotice(mode: self.settings.mode, systemCapturing: self.systemAudio.isCapturing, micCapturing: self.mic.isCapturing)
            }
        }
    }
    func requestSuggestion(mode: SuggestionMode = .reply) {
        manualIntervention()
        guard settings.isEnabled(mode) else { return }
        var snapshot = conversation
        let latestSpeaker: Speaker = settings.mode == .inPerson ? .room : .them
        if !transcript.partialThem.isEmpty {
            let now = Date(), offset = Int(Date().timeIntervalSince(sessionStartedAt ?? Date()) * 1000)
            _ = snapshot.append(.init(id: "manual-preview", speaker: latestSpeaker, text: " " + transcript.partialThem,
                                      startMS: offset, endMS: offset, receivedAt: now))
        }
        let context = snapshot.context()
        let latest = snapshot.candidate(speaker: latestSpeaker, now: Date(), cooldown: 0, force: true, semanticDetection: true)
        guard !context.isEmpty else { statusMessage = "No conversation yet. Type a question below to ask directly."; onShowOverlay?(false); return }
        let query: String
        switch mode {
        case .reply: query = latest ?? "Help me answer the latest substantive question in this conversation."
        case .recap: query = "Summarize the recent conversation, decisions and unresolved questions."
        case .followUp: query = "Suggest one question I can ask the other side next, based on this conversation."
        }
        request(query: query, mode: mode, speaker: mode == .reply ? latestSpeaker : nil, useContext: true,
                contextOverride: context, languageQuestion: latest)
    }
    private final class PendingAnswerBuffer {
        let id: UUID
        let store: SuggestionStore
        var text = ""
        var timer: Task<Void, Never>?
        var lastFlushAt: TimeInterval = 0
        var closed = false
        init(id: UUID, store: SuggestionStore) { self.id = id; self.store = store }
    }
    private var activeDeltaBuffer: PendingAnswerBuffer?
    private static let streamCoalesceInterval: TimeInterval = 0.08

    private func enqueueAnswerDelta(_ delta: String, for buffer: PendingAnswerBuffer, immediate: Bool) {
        guard !buffer.closed, activeDeltaBuffer === buffer, requestID == buffer.id else { return }
        buffer.text.append(delta)
        let now = ProcessInfo.processInfo.systemUptime
        if immediate || now - buffer.lastFlushAt >= Self.streamCoalesceInterval {
            flushAnswerDelta(buffer)
        } else if buffer.timer == nil {
            let remaining = max(0.005, Self.streamCoalesceInterval - (now - buffer.lastFlushAt))
            buffer.timer = Task { @MainActor [weak self, weak buffer] in
                do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return }
                guard !Task.isCancelled, let self, let buffer else { return }
                self.flushAnswerDelta(buffer)
            }
        }
    }

    private func flushAnswerDelta(_ buffer: PendingAnswerBuffer) {
        buffer.timer?.cancel(); buffer.timer = nil
        guard !buffer.closed, activeDeltaBuffer === buffer, requestID == buffer.id else { return }
        guard !buffer.text.isEmpty else { return }
        let chunk = buffer.text
        buffer.text.removeAll(keepingCapacity: true)
        buffer.lastFlushAt = ProcessInfo.processInfo.systemUptime
        buffer.store.appendDelta(chunk)
        publishAnswer(buffer.id, store: buffer.store)
    }

    private func finalizeAnswerBuffer(_ buffer: PendingAnswerBuffer?) {
        guard let buffer else { return }
        buffer.timer?.cancel(); buffer.timer = nil
        if !buffer.closed, !buffer.text.isEmpty {
            let chunk = buffer.text
            buffer.text.removeAll(keepingCapacity: false)
            buffer.store.appendDelta(chunk)
        }
        buffer.closed = true
        if activeDeltaBuffer === buffer { activeDeltaBuffer = nil }
    }

    func askText(_ query: String) { manualIntervention(); request(query: query, mode: .reply, useContext: settings.includeConversation) }
    func cancelAnswer() {
        manualIntervention()
        questionTurn = nil
        finalizeAnswerBuffer(activeDeltaBuffer)
        activeStore?.mark(.cancelled); activeStore?.interrupt()
        if let store = activeStore { publishAnswer(requestID, store: store) }
        requestID = UUID(); answerTask?.cancel(); answerTimeout?.cancel(); answerIsRunning = false
        conversation.finish(success: false, question: activeStore?.question ?? suggestion.question)
        activeStore = nil
        setQuestionState(conversation.phase.rawValue)
    }
    private func request(query: String, mode: SuggestionMode, speaker: Speaker? = nil,
                         delegationID: String? = nil, useContext: Bool = true,
                         automatic: Bool = false, contextOverride: String? = nil, pipelineTrace: PipelineTrace? = nil, languageQuestion: String? = nil, scheduled: QuestionCoordinator.Candidate? = nil) {
        if automatic && scheduled == nil {
            let now = Date()
            let continuing = continuesTurn(speaker: speaker, now: now)
            // Nothing of theirs is waiting, so the addition extends the answer already started or shown.
            let anchor = continuing && !questions.hasPending(from: speaker)
                ? questionTurn.flatMap { turn in answers.first { $0.id == turn.answerID } } : nil
            let outcome = questions.enqueue(query: query, context: contextOverride ?? conversation.context(), speaker: speaker,
                                            delegationID: delegationID, trace: pipelineTrace, sourceID: conversation.latestFragmentID(speaker: speaker),
                                            continuesTurn: continuing, previousQuery: anchor?.store.question, now: now)
            if case .queued(let answerID, let merged) = outcome {
                if merged { mergedAnswerIDs.insert(answerID); if let anchor { supersede(anchor) } }
                questionTurn = (speaker, answerID, now)
            }
            conversation.begin(query, speaker: speaker, now: Date())
            queuedQuestionCount = questions.pending.count; skippedQuestionCount = questions.droppedCount
            syncQueuedAnswers()
            drainQuestions()
            return
        }
        if !automatic { cancelAnswer() }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isTransitioning, !isShuttingDown else { return }
        guard query.count <= 8000 else { suggestion.fail("Keep a manual question under 8,000 characters."); return }
        if sessionStartedAt == nil { beginOrResumeSession(voice: false) }
        let settings = settings, liveKey = answerLiveKey, analysisKey = cachedAnalysisKey
        let embedding = settings.knowledgeMode.usesKnowledgeBase ? try? embeddingProvider() : nil
        let id = scheduled?.answerID ?? UUID(); requestID = id
        sessionAnswerIDs.insert(id)
        let output = answers.first(where: { $0.id == id })?.store ?? SuggestionStore()
        activeStore = output; answerIsRunning = true
        // An answer that replaces the one being read takes the foreground.
        let show = !automatic || (selectedAnswerID.map(supersededAnswerIDs.contains) ?? true)
        if !answers.contains(where: { $0.id == id }) {
            answers.append(AnswerRecord(id: id, questionID: scheduled?.id ?? UUID(), automatic: automatic, sourceFragmentID: scheduled?.sourceID,
                                        createdAt: Date(), store: output, viewed: show, merged: mergedAnswerIDs.contains(id)))
        }
        if show {
            selectedAnswerID = id
            if let index = answers.firstIndex(where: { $0.id == id }) { answers[index].viewed = true }
        }
        let context = useContext ? (contextOverride ?? conversation.context()) : ""
        // Earlier suggested answers travel with the transcript (same switch): the user may have
        // said them aloud even when the microphone transcript missed or garbled them.
        let priorAnswers = useContext && mode == .reply ? recentPriorAnswers(excluding: id) : []
        // The previous question is the last one that was actually answered. The conversation's own
        // record is set when a question is queued, so for automatic answers it was the current one.
        // A merged question already contains the earlier part, so it is not repeated as "previous".
        let merged = scheduled?.baseQuery != nil
        let previous = useContext ? (priorAnswers.last?.question ?? (!merged && conversation.previousQuestion != query ? conversation.previousQuestion : nil)) : nil
        let lastAnswerMarkdown = useContext && mode == .reply ? lastCompletedAnswerText(excluding: id) : nil
        let normalized = RetrievalQuery.formulate(question: query, context: context, previousQuestion: previous, previousAnswer: lastAnswerMarkdown)
        if scheduled == nil { conversation.begin(query, speaker: speaker, now: Date()) }
        questionState = conversation.phase.rawValue
        output.begin(mode: mode, question: query)
        output.trace = pipelineTrace ?? PipelineTrace(id: id)
        output.mark(.analysisDispatched)
        publishAnswer(id, store: output)
        onShowOverlay?(automatic)
        let deltaBuffer = PendingAnswerBuffer(id: id, store: output)
        finalizeAnswerBuffer(activeDeltaBuffer)
        activeDeltaBuffer = deltaBuffer
        answerTimeout?.cancel()
        answerTimeout = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(nanoseconds: UInt64(self.answerTimeoutSeconds * 1_000_000_000)) } catch { return }
            guard self.requestID == id, self.answerIsRunning else { return }
            self.finalizeAnswerBuffer(deltaBuffer)
            self.answerTask?.cancel(); self.requestID = UUID()
            output.fail(ServiceGuide.text("Answer timed out. Try again manually.", "回答超时，请手动重试。", self.settings.language))
            self.publishAnswer(id, store: output); self.answerIsRunning = false; self.activeStore = nil
            self.conversation.finish(success: false, question: query)
            self.drainQuestions()
        }
        let epoch = liveEpoch, started = ProcessInfo.processInfo.systemUptime
        answerTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !deltaBuffer.closed {
                    deltaBuffer.timer?.cancel(); deltaBuffer.timer = nil
                    deltaBuffer.closed = true
                    if self.activeDeltaBuffer === deltaBuffer { self.activeDeltaBuffer = nil }
                }
            }
            do {
                var sources: [RetrievedSource] = []
                do {
                    if !settings.knowledgeMode.usesKnowledgeBase {
                        // General mode must not read documents or start embeddings.
                    } else if let knowledge = self.knowledge {
                        let documents = try await knowledge.documents()
                        if documents.contains(where: { $0.chunkCount > 0 }) {
                            var vector: [Float]?
                            do {
                                guard let embedding else { throw CopilotError.message("Embedding unavailable") }
                                // An index built with another embedding model cannot use this vector.
                                if documents.contains(where: { $0.chunkCount > 0 && $0.embeddingModel == embedding.model }) {
                                    output.mark(.embeddingStart)
                                    vector = try await embedding.embed([normalized.semantic]).first
                                    try Task.checkCancellation(); guard self.requestID == id else { return }
                                    output.mark(.embeddingComplete)
                                }
                            } catch {
                                try Task.checkCancellation()
                                guard self.requestID == id else { return }
                                output.warning = "Semantic retrieval unavailable; using local keyword search."
                            }
                            sources = try await knowledge.retrieve(query: normalized, vector: vector, model: embedding?.model ?? settings.selectedEmbeddingIdentity, limit: settings.retrievalCount)
                        }
                    } else { throw CopilotError.message("Knowledge unavailable") }
                } catch {
                    try Task.checkCancellation()
                    guard self.requestID == id else { return }
                    output.warning = settings.knowledgeMode == .hybrid
                        ? "Knowledge database unavailable; answering from general context."
                        : "Knowledge database unavailable; strict mode cannot answer without evidence."
                }
                try Task.checkCancellation(); guard self.requestID == id else { return }
                output.sources = sources
                output.retrievalMS = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                output.mark(.ragComplete)
                if settings.knowledgeMode == .knowledgeBaseOnly && sources.isEmpty {
                    // Written locally without a model call: add the other built-in language when it is a chosen translation.
                    let question = languageQuestion ?? query
                    let chinese = settings.answerLanguage.localFallbackIsChinese(question: question)
                    var missing = settings.answerLanguage.missingEvidence(question: question)
                    let translations = settings.effectiveTranslationLanguages
                    if chinese && translations.contains(.english) { missing += "\n" + AnswerLanguage.english.missingEvidence(question: question) }
                    if !chinese && translations.contains(where: \.isChinese) { missing += "\n" + AnswerLanguage.chinese.missingEvidence(question: question) }
                    output.appendDelta(missing)
                } else {
                    var answer = AnswerRequest(query: normalized, conversation: context, scenario: settings.scenario, sources: sources, mode: mode,
                                               knowledgeMode: settings.knowledgeMode, answerLanguage: settings.answerLanguage, translationLanguages: settings.effectiveTranslationLanguages, additionalAnswerInstructions: settings.additionalAnswerInstructions, languageQuestion: languageQuestion,
                                               recentAnswers: priorAnswers)
                    answer.onStreamProgress = { [weak self] stage, time in
                        guard let coordinator = self else { return }
                        await MainActor.run {
                            guard coordinator.requestID == id, output.isLoading else { return }
                            output.mark(stage, at: time)
                            coordinator.publishAnswer(id, store: output)
                        }
                    }
                    let reasoning: any ReasoningProvider = self.isMock ? (self.mockReasoning ?? MockReasoningProvider()) :
                        try ReasoningProviderFactory.make(settings: settings, liveKey: liveKey, analysisKey: analysisKey)
                    output.mark(.modelRequest)
                    var first = true
                    for try await delta in reasoning.stream(answer) {
                        try Task.checkCancellation(); guard self.requestID == id else { return }
                        guard !delta.isEmpty else { continue }
                        if first {
                            output.firstTextMS = Int((ProcessInfo.processInfo.systemUptime - started) * 1000); first = false
                            output.mark(.firstToken)
                            self.enqueueAnswerDelta(delta, for: deltaBuffer, immediate: true)
                        } else {
                            // Coalesce high-frequency streaming deltas (~12 Hz) with a flush timer so
                            // idle tails still appear promptly without per-token full-window redraws.
                            self.enqueueAnswerDelta(delta, for: deltaBuffer, immediate: false)
                        }
                    }
                    self.finalizeAnswerBuffer(deltaBuffer)
                }
                guard self.requestID == id else { return }
                self.finalizeAnswerBuffer(deltaBuffer)
                output.mark(.answerComplete)
                output.finish(); self.conversation.finish(success: true, question: query)
                if let delegationID, self.liveEpoch == epoch {
                    let summary = "Assistance completed in the text overlay for the question. Brief result: " + String(output.text.prefix(900))
                    (speaker == .room ? self.micLive : self.systemLive)?.appendContext(summary, delegationID: delegationID)
                }
            } catch {
                guard self.requestID == id, !Task.isCancelled else { return }
                self.finalizeAnswerBuffer(deltaBuffer)
                output.mark(.failed)
                output.fail(error.localizedDescription); self.conversation.finish(success: false, question: query)
            }
            guard self.requestID == id else { return }
            self.answerTimeout?.cancel(); self.answerIsRunning = false; self.activeStore = nil
            self.publishAnswer(id, store: output)
            self.drainQuestions()
            self.setQuestionState(self.conversation.phase.rawValue)
            if self.pendingAutomatic != nil { self.scheduleAutomatic() }
            self.layaGate.retryPending()
        }
    }
    /// The other side is still adding to its question: same speaker, you have not spoken since,
    /// and its answer is waiting, running, or finished moments ago. In person all voices share
    /// one microphone, and with the microphone off you cannot be heard, so there only the gap
    /// since the last question counts.
    private func continuesTurn(speaker: Speaker?, now: Date) -> Bool {
        guard settings.continuousQuestionPolicy == .update, speaker != .you,
              let turn = questionTurn, turn.speaker == speaker else { return false }
        // Without your own microphone the app cannot hear you answer: only the gap counts.
        if speaker == .room || !(isMock || mic.isCapturing) { return now.timeIntervalSince(turn.lastQuestionAt) <= roomTurnSeconds }
        if let own = lastOwnSpeechAt, own >= turn.lastQuestionAt { return false }
        guard let record = answers.first(where: { $0.id == turn.answerID }) else { return questions.hasPending(from: speaker) }
        guard !record.store.isLoading, record.store.state != .queued, let done = record.store.completedAt else { return true }
        return now.timeIntervalSince(done) <= turnQuietSeconds
    }
    /// The question this answer was for has been extended: stop it if it is still running and
    /// point to the combined answer. It stays in history and navigation.
    private func supersede(_ record: AnswerRecord) {
        supersededAnswerIDs.insert(record.id)
        let note = ServiceGuide.text("The question continued; both parts are answered together in the next answer.",
                                     "对方补充了问题，已合并到下一条回答。", settings.language)
        if record.store.isLoading, requestID == record.id {
            finalizeAnswerBuffer(activeDeltaBuffer)
            record.store.mark(.cancelled); record.store.interrupt(note)
            requestID = UUID(); answerTask?.cancel(); answerTimeout?.cancel(); answerIsRunning = false
            activeStore = nil
        } else {
            record.store.warning = note
        }
        publishAnswer(record.id, store: record.store)
    }
    /// Completed suggested answers (reply mode) before `id`, oldest first, at most three. A completed
    /// answer that was later merged still counts: it was shown, and may already have been said.
    /// Only the current session's answers: after Stop the overlay keeps the archived round's
    /// answers on screen, but a new round must not send them as context.
    private func completedReplies(excluding id: UUID) -> [AnswerRecord] {
        answers.filter { $0.id != id && sessionAnswerIDs.contains($0.id) && $0.store.mode == .reply
            && $0.store.state == .completed && !$0.store.text.isEmpty }
            .sorted { $0.createdAt < $1.createdAt }
            .suffix(3).map { $0 }
    }
    private func recentPriorAnswers(excluding id: UUID) -> [PriorAnswer] {
        completedReplies(excluding: id).compactMap { PriorAnswer(question: $0.store.question, markdown: $0.store.text) }
    }
    private func lastCompletedAnswerText(excluding id: UUID) -> String? { completedReplies(excluding: id).last?.store.text }
    private func startIndexMigration() {
        let includeRemote = settings.embeddingService == .local
        guard !isMock, !isIndexing, !isShuttingDown, let knowledge else { return }
        let needsMigration = knowledgeDocuments.contains(where: { $0.embeddingModel != LocalModelKind.embeddingIdentity && (includeRemote || $0.embeddingModel.hasPrefix("local:")) })
        let hasRetired = KnowledgeIndex.hasRetiredModels(models: localModels.root, laya: laya.root)
        guard needsMigration || hasRetired else { return }
        isIndexing = true
        knowledgeTask = Task {
            defer { isIndexing = false; knowledgeTask = nil }
            if needsMigration {
                let provider = LocalEmbeddingProvider(directory: LocalModelKind.embedding.location(in: localModels.root))
                do {
                    let pending = try await knowledge.migrateToArctic(provider: provider, includeRemote: includeRemote)
                    knowledgeMessage = pending.isEmpty ? "Arctic index migration complete." : "Original file or retry required: " + pending.joined(separator: ", ")
                } catch { knowledgeMessage = error.localizedDescription }
                provider.close()
                await refreshKnowledge()
            }
            if hasRetired { await removeRetiredModelsAfterMigration(knowledge, includeRemote: includeRemote) }
        }
    }

    /// Deletes the BGE model and the old Python/MLX Laya runtime left by 2.9.x and earlier, once
    /// the bundled models check out and every index uses Arctic. Otherwise keeps them quietly: a
    /// document still waiting for its original file keeps the old files until a later launch.
    private func removeRetiredModelsAfterMigration(_ knowledge: KnowledgeIndex, includeRemote: Bool) async {
        guard !Task.isCancelled, !isShuttingDown,
              LocalModelKind.embedding.isInstalled(in: localModels.root), laya.isInstalled,
              let removed = try? await knowledge.removeRetiredModels(models: localModels.root, laya: laya.root, includeRemote: includeRemote),
              removed > 0 else { return }
        knowledgeMessage = knowledgeMessage == "Arctic index migration complete."
            ? "Arctic index migration complete. Model files left by earlier versions were removed."
            : "Model files left by earlier versions were removed."
    }

    func cleanRetiredModels() {
        guard !isIndexing, !isShuttingDown, let knowledge else { return }
        guard LocalModelKind.embedding.isInstalled(in: localModels.root), laya.isInstalled else {
            knowledgeMessage = "Verify the bundled models before cleaning legacy files."
            return
        }
        isIndexing = true
        knowledgeTask = Task {
            defer { isIndexing = false; knowledgeTask = nil }
            do {
                let removed = try await knowledge.removeRetiredModels(models: localModels.root, laya: laya.root, includeRemote: settings.embeddingService == .local)
                knowledgeMessage = "Removed legacy model directories: " + String(removed)
            } catch { knowledgeMessage = error.localizedDescription }
        }
    }

    func refreshKnowledge() async {
        guard let knowledge else { return }
        do { knowledgeDocuments = try await knowledge.documents(); prepareLocalRetrieval() }
        catch { knowledgeMessage = error.localizedDescription }
    }
    private func indexingCallback(offset: Int, count: Int) -> @Sendable (String, Double) async -> Void {
        { [weak self] id, value in
            guard let self else { return }
            await self.updateIndexing(id: id, value: value, offset: offset, count: count)
        }
    }
    private func updateIndexing(id: String, value: Double, offset: Int, count: Int) async {
        indexingDocumentID = id
        // Each document has equal weight, including the actual completed portion of the
        // active document. The denominator stays fixed for this batch, not the library.
        indexingCompletedDocumentCount = offset + (value == 1 ? 1 : 0)
        indexingProgress = (Double(offset) + value) / Double(max(1, count))
        if value == 0 || value == 1 { await refreshKnowledge() }
    }
    private func beginIndexing(count: Int) {
        indexingDocumentCount = count
        indexingCompletedDocumentCount = 0
        indexingProgress = 0
        indexingSucceeded = false
        indexingDocumentID = nil
        isIndexing = true
    }
    func importDocuments(_ urls: [URL]) {
        guard !isIndexing, !isShuttingDown, let knowledge else { return }
        let documents: [URL]
        do { documents = try DocumentImport.validate(urls) }
        catch { knowledgeMessage = error.localizedDescription; return }
        guard !documents.isEmpty else { return }
        beginIndexing(count: documents.count)
        knowledgeTask = Task {
            defer { isIndexing = false; indexingDocumentID = nil; knowledgeTask = nil }
            do {
                if !isMock, settings.embeddingService == .openAI { _ = try credential() }
                let provider = try embeddingProvider(requireReady: true)
                for (offset, url) in documents.enumerated() {
                    guard !isShuttingDown, !Task.isCancelled else { break }
                    knowledgeMessage = "Indexing \(url.lastPathComponent)…"
                    do { _ = try await knowledge.importDocument(url, provider: provider, progress: indexingCallback(offset: offset, count: documents.count)) }
                    catch { knowledgeMessage = error.localizedDescription; await refreshKnowledge(); return }
                    await refreshKnowledge()
                }
                guard !isShuttingDown, !Task.isCancelled else { return }
                indexingSucceeded = true
                knowledgeMessage = "Indexing complete. Retrieval is local."
            } catch { knowledgeMessage = error.localizedDescription }
        }
    }
    func reindex(_ document: KnowledgeDocument) {
        guard !isIndexing, !isShuttingDown, let knowledge else { return }
        beginIndexing(count: 1)
        knowledgeTask = Task {
            defer { isIndexing = false; indexingDocumentID = nil; knowledgeTask = nil }
            do {
                knowledgeMessage = "Re-indexing \(document.name)…"
                if !isMock, settings.embeddingService == .openAI { _ = try credential() }
                _ = try await knowledge.reindex(document, provider: embeddingProvider(requireReady: true), progress: indexingCallback(offset: 0, count: 1))
                guard !isShuttingDown, !Task.isCancelled else { return }
                indexingSucceeded = true
                knowledgeMessage = "Re-indexing complete."
            } catch { knowledgeMessage = error.localizedDescription }
            await refreshKnowledge()
        }
    }
    func deleteDocument(_ document: KnowledgeDocument) {
        guard !isIndexing, !isShuttingDown, let knowledge else { return }
        let token = UUID()
        knowledgeDeleteTasks[token] = Task {
            defer { knowledgeDeleteTasks[token] = nil }
            do { try await knowledge.delete(document.id); knowledgeMessage = "Deleted local document and index." }
            catch { knowledgeMessage = error.localizedDescription }
            await refreshKnowledge()
        }
    }
    func reindexAll() {
        guard !isIndexing, !isShuttingDown, let knowledge else { return }
        let documents = knowledgeDocuments
        guard !documents.isEmpty else { return }
        beginIndexing(count: documents.count)
        knowledgeTask = Task {
            defer { isIndexing = false; indexingDocumentID = nil; knowledgeTask = nil }
            do {
                if !isMock, settings.embeddingService == .openAI { _ = try credential() }
                let provider = try embeddingProvider(requireReady: true)
                for (offset, document) in documents.enumerated() {
                    guard !isShuttingDown, !Task.isCancelled else { break }
                    knowledgeMessage = "Re-indexing \(document.name)…"
                    _ = try await knowledge.reindex(document, provider: provider, progress: indexingCallback(offset: offset, count: documents.count))
                    await refreshKnowledge()
                }
                guard !isShuttingDown, !Task.isCancelled else { return }
                indexingSucceeded = true
                knowledgeMessage = "Re-indexing complete."
            } catch { knowledgeMessage = error.localizedDescription }
            await refreshKnowledge()
        }
    }
}
