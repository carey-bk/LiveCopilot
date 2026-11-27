import Foundation

/// Fixed diagnostic vocabulary: no transcript, prompt, credential or arbitrary error strings.
enum LayaGateEvent: String, CaseIterable, Sendable {
    case ownSpeechStarted, ownSpeechEnded, otherSpeechStarted, otherSpeechEnded
    case inputReceived, received, predictionStarted, predictionCompleted, dispatched, discarded
    case disabled, loading, unavailable, captureInactive, ownSpeech, ownTranscript
    case emptyInput, shortPreview, noCandidate, duplicate, expired, predicting
    case waitingFinal, waitingSilence, belowThreshold, cooldown, busy, failed, idle, staleCandidate
    /// Remote-mode microphone speech that follows the far end (speaker echo): held, or discarded.
    case echoHeld, echoIgnored
    /// What an interruption retired: a pending question, and/or a question-judgement in flight.
    case candidateRetired, predictionRetired
    /// You talked over the other side; their question stays pending.
    case overlapKept

    func label(_ language: AppLanguage) -> String {
        let pair: (String, String)
        switch self {
        case .disabled: pair = ("Automatic answers off", "自动回答已关闭")
        case .loading: pair = ("Preparing automatic answers…", "正在准备自动回答…")
        case .unavailable, .failed: pair = ("Automatic answers unavailable. Check Services in Settings.", "自动回答暂不可用，请检查服务设置")
        case .captureInactive: pair = ("Start listening to receive questions", "开始聆听后接收问题")
        case .ownSpeech, .ownTranscript: pair = ("Listening to you", "正在听你说")
        case .predictionStarted, .predicting: pair = ("Checking the question…", "正在理解问题…")
        case .dispatched: pair = ("Preparing an answer…", "正在准备回答…")
        case .busy: pair = ("Waiting for the current answer", "等待当前回答完成")
        case .belowThreshold: pair = ("Waiting for a clearer question", "等待更明确的问题")
        case .duplicate: pair = ("This question has been handled", "这个问题已处理")
        case .shortPreview, .waitingFinal, .waitingSilence, .cooldown: pair = ("Waiting for the question to finish", "等待问题说完")
        default: pair = ("Listening for the next question", "正在聆听，等待下一个问题")
        }

        return ServiceGuide.text(pair.0, pair.1, language)
    }
}

/// In-memory, current-listening-session diagnostics, safe to include in the public summary.
/// Survives stopping listening so users can export afterward; a new session resets counts.
enum LayaGateDiagnostics {
    private static let lock = NSLock()
    private static var counts: [String: Int] = [:]
    private static var last = "idle"
    private static var started: Date?
    private static var recent: [String] = []
    static func begin() {
        lock.lock(); defer { lock.unlock() }
        counts = [:]; last = "idle"; started = Date(); recent = []
    }
    static func record(_ event: LayaGateEvent) {
        lock.lock(); defer { lock.unlock() }
        counts[event.rawValue, default: 0] += 1; last = event.rawValue
        recent.append("\(ISO8601DateFormatter().string(from: Date())) \(event.rawValue)")
        recent = Array(recent.suffix(32))
    }
    static func snapshot() -> String {
        lock.lock(); defer { lock.unlock() }
        guard let started else { return "No listening session in this process. Counters are not persisted across restarts." }
        return "Session started: \(ISO8601DateFormatter().string(from: started))\nLast event: \(last)\n" +
            LayaGateEvent.allCases.map { "\($0.rawValue): \(counts[$0.rawValue, default: 0])" }.joined(separator: "\n") +
            "\nRecent events (maximum 32):\n" + recent.joined(separator: "\n") +
            "\nCounts are events/state transitions, not unique questions; no transcript content is collected."
    }
}

/// Semantic eligibility comes only from Laya. Text rules do not override its score.
/// Final ASR, silence, cooldown, speaker and lifecycle guards remain in the controller.
enum LayaTriggerDecision: String, Sendable {
    case belowThreshold, threshold
    var shouldTrigger: Bool { self == .threshold }
    static func evaluate(score: Double, threshold: Double) -> Self {
        guard score.isFinite, (0...1).contains(score), threshold.isFinite else { return .belowThreshold }
        return score >= threshold ? .threshold : .belowThreshold
    }
}

struct LayaDiagnosticResult: Sendable {
    let score: Double
    let threshold: Double
    let decision: LayaTriggerDecision
    /// Preparation and local prediction/IPC are measured separately. Neither is full trigger latency.
    let preparationMS: Double
    let predictionMS: Double
}

struct LayaTriggerInput: Equatable, Sendable {
    let text: String
    let context: String
    let speaker: Speaker
    let isFinal: Bool
    var trace: PipelineTrace? = nil
    var answerContext: String? = nil
    var sourceID: String? = nil
}

/// Scores revisions as they arrive, but only dispatches a committed, quiet turn.
/// Transcript content and deduplication keys stay in memory and are never logged.
@MainActor final class LayaTriggerController {
    struct Timing {
        let throttle: TimeInterval
        let quiet: TimeInterval
        let expiry: TimeInterval
        /// Talking within this long after the other side stops does not cancel their question.
        let ownSpeechGrace: TimeInterval

        init(throttle: TimeInterval = 0.35, quiet: TimeInterval = 0.5, expiry: TimeInterval = 25,
             ownSpeechGrace: TimeInterval = LayaTriggerController.ownSpeechGrace) {
            self.throttle = Self.valid(throttle, fallback: 0.35)
            self.quiet = Self.valid(quiet, fallback: 0.5)
            self.expiry = Self.valid(expiry, fallback: 25)
            self.ownSpeechGrace = Self.valid(ownSpeechGrace, fallback: LayaTriggerController.ownSpeechGrace)
        }

        fileprivate static func valid(_ value: TimeInterval, fallback: TimeInterval) -> TimeInterval {
            value.isFinite ? min(86_400, max(0, value)) : fallback
        }
    }

    var onError: ((String) -> Void)?
    var onDecision: ((Double) -> Void)?
    var onEvent: ((LayaGateEvent) -> Void)?
    private var lastWait: LayaGateEvent?
    private func wait(_ event: LayaGateEvent) {
        guard lastWait != event else { return }; lastWait = event; onEvent?(event)
    }
    var onTrace: ((PipelineTrace, PipelineTrace.Stage) -> Void)?

    private struct Candidate {
        let id: UInt64
        let key: String
        var input: LayaTriggerInput
        var expiresAt: TimeInterval
        var finalAt: TimeInterval?
        var attempted = false
        var score: Double?
        var deferred = false
        var trace = PipelineTrace()
        /// You began talking right after this question ended (a filler while waiting, or the
        /// start of your answer). That does not cancel it; it is answered anyway.
        var allowOwnSpeech = false
    }

    private struct Flight {
        let id: UInt64
        let generation: UInt64
        let key: String
    }

    private let predict: (String, String) async throws -> Double
    private let onTrigger: (LayaTriggerInput) -> Bool
    private let timing: Timing
    private var enabled = false
    private var threshold = 0.8
    private var cooldown: TimeInterval = 7
    private var generation: UInt64 = 0
    private var nextID: UInt64 = 0
    private var candidate: Candidate?
    private var flight: Flight?
    private var speaking = Set<Speaker>()
    /// When the other side last stopped speaking.
    private var otherSpeechEndAt: TimeInterval?
    /// While you talk: until when a final transcript of their just-finished question is still accepted.
    private var ownToleranceUntil: TimeInterval?
    /// Default grace: talking within this long after the other side stops does not cancel their question.
    nonisolated static let ownSpeechGrace: TimeInterval = 3
    /// Extra time for their final transcript to arrive after you started talking.
    static let finalTranscriptLag: TimeInterval = 3
    private var lastActivityAt: TimeInterval = 0
    private var lastSpeechEndAt: TimeInterval?
    private var lastPredictionAt: TimeInterval?
    private var lastTriggerAt: TimeInterval?
    private var suppressedSources: [String: String] = [:]
    private var handled = Set<String>()
    private var handledOrder: [String] = []
    private var dispatching = false
    private var predictionTask: Task<Void, Never>?
    private var throttleTask: Task<Void, Never>?
    private var dispatchTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?

    /// Timing is injectable for regression checks; ordinary callers use the two closures.
    init(predict: @escaping (String, String) async throws -> Double,
         onTrigger: @escaping (LayaTriggerInput) -> Bool,
         timing: Timing = Timing()) {
        self.predict = predict
        self.onTrigger = onTrigger
        self.timing = timing
    }

    deinit {
        predictionTask?.cancel()
        throttleTask?.cancel()
        dispatchTask?.cancel()
        expiryTask?.cancel()
    }

    func configure(enabled: Bool, threshold: Double = 0.8, cooldown: TimeInterval = 7) {
        self.threshold = threshold.isFinite ? min(1, max(0, threshold)) : 0.8
        self.cooldown = Timing.valid(cooldown, fallback: 7)
        if self.enabled != enabled {
            invalidateCurrent(rememberCurrent: true)
            self.enabled = enabled
        }
        attemptDispatch()
    }

    func submit(_ input: LayaTriggerInput) {
        onEvent?(.received)
        lastWait = nil
        guard enabled else { wait(.disabled); return }
        let key = Self.key(for: input.text)
        guard !key.isEmpty else { wait(.emptyInput); return }
        if input.speaker == .you { ownTranscript(); return }
        let now0 = Self.now
        let tolerated = ownToleranceUntil.map { now0 <= $0 } ?? false
        // Talking over the other side (agreeing, "嗯", starting to answer) does not end their turn:
        // their words keep being scored while they speak. Their question finishing just as you
        // start talking is accepted too. Preserve stale replay protection for the rest: only a
        // distinct committed ASR event can distinguish a genuinely repeated question.
        guard !speaking.contains(.you) || otherSideSpeaking || (tolerated && input.isFinal) else {
            // A late revision inside the tolerance window is skipped, not remembered, so the
            // final it precedes is still accepted.
            if tolerated { wait(.ownSpeech); return }
            if input.isFinal, let sourceID = input.sourceID {
                suppressedSources[key] = sourceID
                if suppressedSources.count > 128, let oldest = suppressedSources.keys.first { suppressedSources.removeValue(forKey: oldest) }
            } else { remember(key) }
            wait(.ownSpeech); return
        }
        if let suppressed = suppressedSources[key] {
            guard input.isFinal, let sourceID = input.sourceID, sourceID != suppressed else { wait(.duplicate); return }
            suppressedSources.removeValue(forKey: key)
        }
        guard !handled.contains(key) else { wait(.duplicate); return }
        if expireIfNeeded(), handled.contains(key) { return }

        let now = Self.now
        if var current = candidate, current.key == key {
            if current.input.isFinal && !input.isFinal { return }
            // Reuse a score only for the same semantic input. A context revision
            // invalidates an in-flight result without renewing the candidate's lifetime.
            if current.input.context != input.context || current.input.speaker != input.speaker {
                nextID &+= 1
                candidate = Candidate(id: nextID, key: key, input: input,
                                      expiresAt: current.expiresAt,
                                      finalAt: current.finalAt ?? (input.isFinal ? now : nil),
                                      deferred: current.deferred, trace: current.trace,
                                      allowOwnSpeech: current.allowOwnSpeech || (speaking.contains(.you) && (tolerated || otherSideSpeaking)))
                if input.isFinal && !current.input.isFinal {
                    candidate?.trace.mark(.asrStable, at: now)
                    if let trace = candidate?.trace { onTrace?(trace, .asrStable) }
                    lastActivityAt = now
                }
                dispatchTask?.cancel(); dispatchTask = nil
                scheduleExpiry()
                startPredictionIfNeeded()
                return
            }
            // Duplicate finals/punctuation cannot renew the quiet window or expiry.
            if current.input.isFinal { return }
            if current.input.speaker == input.speaker {
                guard input.isFinal else { return }
                current.input = input
                current.finalAt = now
                current.trace.mark(.asrStable, at: now)
                onTrace?(current.trace, .asrStable)
                current.expiresAt = now + timing.expiry
                candidate = current
                lastActivityAt = now
                scheduleExpiry()
                attemptDispatch()
                return
            }
        }

        // Once a committed turn is superseded, a delayed replay of that final
        // must not replace the newer candidate. Partial revisions may still retract.
        if let current = candidate, current.input.isFinal { remember(current.key) }
        nextID &+= 1
        candidate = Candidate(id: nextID, key: key, input: input,
                              expiresAt: now + timing.expiry, finalAt: input.isFinal ? now : nil,
                              trace: PipelineTrace(origin: min(now, lastSpeechEndAt ?? now)),
                              allowOwnSpeech: speaking.contains(.you) && (tolerated || otherSideSpeaking))
        if input.isFinal {
            candidate?.trace.mark(.asrStable, at: now)
            if let trace = candidate?.trace { onTrace?(trace, .asrStable) }
        }
        if let ended = lastSpeechEndAt, speaking.isEmpty {
            candidate?.trace.mark(.questionEnd, at: ended)
            if let trace = candidate?.trace { onTrace?(trace, .questionEnd) }
        }
        lastActivityAt = now
        dispatchTask?.cancel()
        dispatchTask = nil
        scheduleExpiry()
        startPredictionIfNeeded()
    }

    func setSpeaking(_ active: Bool, speaker: Speaker) {
        let changed: Bool
        if active { changed = speaking.insert(speaker).inserted }
        else { changed = speaking.remove(speaker) != nil }
        guard changed else { return }
        if active { lastSpeechEndAt = nil }
        if !active, speaker != .you {
            otherSpeechEndAt = Self.now
            // They finished while you were talking over them: their final transcript, which
            // arrives a little later, is still their question.
            if speaking.contains(.you) {
                ownToleranceUntil = Self.now + timing.ownSpeechGrace + Self.finalTranscriptLag
                candidate?.allowOwnSpeech = true
            }
        }
        if active, speaker == .you {
            if otherSideSpeaking {
                // Talking over them (agreeing, a filler, starting early) keeps their question;
                // whether it needs an answer is left to its score once they finish.
                candidate?.allowOwnSpeech = true
                onEvent?(.overlapKept)
                wait(.ownSpeech)
            } else if let until = toleranceUntil() {
                // Right after their question: a filler or the start of an answer keeps it alive.
                ownToleranceUntil = until
                candidate?.allowOwnSpeech = true
                wait(.ownSpeech)
            } else {
                ownToleranceUntil = nil
                invalidateCurrent(rememberCurrent: true); wait(.ownSpeech)
            }
        }
        if !active, speaker == .you { ownToleranceUntil = nil }
        lastActivityAt = Self.now
        dispatchTask?.cancel()
        dispatchTask = nil
        if !active {
            lastSpeechEndAt = Self.now
            candidate?.trace.mark(.questionEnd)
            if let trace = candidate?.trace { onTrace?(trace, .questionEnd) }
            attemptDispatch()
        }
        // A question kept through your talking does not wait for you to stop.
        else if speaker == .you, candidate?.allowOwnSpeech == true { attemptDispatch() }
    }

    /// Ends the current lifecycle, including deduplication and cooldown history.
    /// Configuration is retained; a subsequent submit starts a fresh lifecycle.
    func reset() {
        invalidateCurrent(rememberCurrent: false)
        suppressedSources.removeAll()
        handled.removeAll()
        handledOrder.removeAll()
        speaking.removeAll()
        otherSpeechEndAt = nil
        ownToleranceUntil = nil
        lastActivityAt = 0
        lastSpeechEndAt = nil
        lastPredictionAt = nil
        lastTriggerAt = nil
        lastWait = nil
    }

    /// Retires both the visible revision and any older prediction still completing.
    func manualIntervention() {
        invalidateCurrent(rememberCurrent: true)
    }

    /// Your own words were transcribed. Right after the other side's question they do not
    /// cancel it; later they mean you are answering by yourself.
    func ownTranscript() {
        if otherSideSpeaking { candidate?.allowOwnSpeech = true; wait(.ownTranscript); return }
        if candidate?.allowOwnSpeech == true || (ownToleranceUntil.map { Self.now <= $0 } ?? false) {
            wait(.ownTranscript); return
        }
        if !speaking.contains(.you), let until = toleranceUntil() {
            // A transcript can arrive without a separate speech-start notification.
            ownToleranceUntil = until
            candidate?.allowOwnSpeech = true
            wait(.ownTranscript); return
        }
        invalidateCurrent(rememberCurrent: true)
        wait(.ownTranscript)
    }

    /// The other side has stopped (or its question is already final) within the grace period:
    /// returns how long their final transcript is still accepted. Nil while they are still talking.
    private func toleranceUntil() -> TimeInterval? {
        guard !speaking.contains(where: { $0 != .you }) else { return nil }
        let questionFinal = candidate.flatMap { $0.input.speaker == .you ? nil : $0.finalAt }
        guard let reference = [otherSpeechEndAt, questionFinal].compactMap({ $0 }).max(),
              Self.now - reference <= timing.ownSpeechGrace else { return nil }
        return reference + timing.ownSpeechGrace + Self.finalTranscriptLag
    }
    private var otherSideSpeaking: Bool { speaking.contains { $0 != .you } }
    /// You talking blocks this candidate unless it was allowed to continue.
    private func ownSpeechBlocks(_ current: Candidate?) -> Bool {
        speaking.contains(.you) && current?.allowOwnSpeech != true
    }

    /// Call when answer generation becomes available. A busy callback is never polled
    /// automatically and its cached score is reused until the candidate expires.
    func retryPending() {
        guard !expireIfNeeded() else { return }
        candidate?.deferred = false
        attemptDispatch()
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func key(for text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX"))
        var normalized = folded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        // Ignore sentence-ending punctuation, but preserve decimals, contractions,
        // and names such as C# so distinct follow-ups keep distinct identities.
        while let last = normalized.last, last.isWhitespace || ".!?。！？…".contains(last) {
            normalized.removeLast()
        }
        return normalized
    }

    private static func sleep(_ duration: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64((max(0, duration) * 1_000_000_000).rounded(.up)))
    }

    private func remember(_ key: String) {
        guard handled.insert(key).inserted else { return }
        handledOrder.append(key)
        if handledOrder.count > 128 { handled.remove(handledOrder.removeFirst()) }
    }

    private func invalidateCurrent(rememberCurrent: Bool) {
        if rememberCurrent {
            if let key = candidate?.key { remember(key); onEvent?(.candidateRetired) }
            if let flight {
                remember(flight.key)
                // An older flight was already retired by a previous interruption.
                if flight.generation == generation { onEvent?(.predictionRetired) }
            }
        }
        generation &+= 1
        candidate = nil
        // Retire its result without cancelling a healthy persistent worker on every
        // own-speech/manual event. Explicit runtime stop still terminates inference.
        // Keep the physical slot occupied until this bounded request settles.
        throttleTask?.cancel()
        throttleTask = nil
        dispatchTask?.cancel()
        dispatchTask = nil
        expiryTask?.cancel()
        expiryTask = nil
    }

    @discardableResult private func expireIfNeeded() -> Bool {
        guard let current = candidate, Self.now >= current.expiresAt else { return false }
        invalidateCurrent(rememberCurrent: true)
        wait(.expired)
        return true
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard let current = candidate else { expiryTask = nil; return }
        let epoch = generation
        let delay = current.expiresAt - Self.now
        expiryTask = Task { [weak self] in
            do { try await Self.sleep(delay) } catch { return }
            guard !Task.isCancelled, let self, self.generation == epoch,
                  self.candidate?.id == current.id else { return }
            self.expiryTask = nil
            if !self.expireIfNeeded() { self.scheduleExpiry() }
        }
    }

    private func startPredictionIfNeeded() {
        guard !expireIfNeeded(), enabled, !ownSpeechBlocks(candidate),
              var current = candidate, !current.attempted, predictionTask == nil else { return }
        let interval = current.input.isFinal ? min(timing.throttle, 0.05) : timing.throttle
        let delay = (lastPredictionAt.map { $0 + interval } ?? Self.now) - Self.now
        if delay > 0 {
            // The first revision schedules a fixed throttle deadline. Later revisions
            // only replace the candidate; they do not push that deadline back.
            guard throttleTask == nil else { return }
            let epoch = generation
            throttleTask = Task { [weak self] in
                do { try await Self.sleep(delay) } catch { return }
                guard !Task.isCancelled, let self, self.generation == epoch else { return }
                self.throttleTask = nil
                self.startPredictionIfNeeded()
            }
            return
        }
        throttleTask?.cancel()
        throttleTask = nil
        onEvent?(.predictionStarted)
        wait(.predicting)
        current.attempted = true
        current.trace.mark(.jevStart)
        onTrace?(current.trace, .jevStart)
        candidate = current
        lastPredictionAt = Self.now
        let request = Flight(id: current.id, generation: generation, key: current.key)
        flight = request
        let predict = self.predict
        let input = current.input
        predictionTask = Task { [weak self] in
            guard !Task.isCancelled, self?.generation == request.generation else {
                self?.finishPrediction(request, result: .failure(CancellationError()), cancelled: true)
                return
            }
            let result: Result<Double, Error>
            do { result = .success(try await predict(input.text, input.context)) }
            catch { result = .failure(error) }
            self?.finishPrediction(request, result: result, cancelled: Task.isCancelled)
        }
    }

    private func finishPrediction(_ request: Flight, result: Result<Double, Error>, cancelled: Bool) {
        guard flight?.id == request.id else { return }
        flight = nil
        predictionTask = nil
        guard !cancelled, generation == request.generation, enabled,
              !ownSpeechBlocks(candidate), !expireIfNeeded(), candidate?.id == request.id else {
            onEvent?(.discarded)
            startPredictionIfNeeded()
            return
        }
        switch result {
        case .success(let score) where score.isFinite && (0...1).contains(score):
            candidate?.score = score
            candidate?.trace.mark(.jevEnd)
            if let trace = candidate?.trace { onTrace?(trace, .jevEnd) }
            onEvent?(.predictionCompleted)
            onDecision?(score)
            attemptDispatch()
        case .success:
            wait(.failed)
            onError?("Laya returned an invalid confidence; automatic suggestion skipped.")
        case .failure:
            // Error descriptions from a worker may contain its input. Keep the
            // diagnostic generic, and never fall back to a punctuation heuristic.
            // Lifecycle cancellations were filtered above; an independently
            // cancelled worker is still a failure of this active prediction.
            wait(.failed)
            onError?("Laya prediction failed; automatic suggestion skipped.")
        }
        startPredictionIfNeeded()
    }

    private func attemptDispatch() {
        dispatchTask?.cancel()
        dispatchTask = nil
        guard !expireIfNeeded(), enabled, !dispatching, let current = candidate else { return }
        guard !ownSpeechBlocks(current), current.input.speaker != .you else { wait(.ownSpeech); return }
        guard let score = current.score else { if current.attempted { wait(.predicting) }; return }
        guard LayaTriggerDecision.evaluate(score: score, threshold: threshold).shouldTrigger else { wait(.belowThreshold); return }
        guard current.input.isFinal, let finalAt = current.finalAt else { wait(.waitingFinal); return }
        // Only the other side still talking delays it; your own talking was already allowed above.
        guard speaking.subtracting([.you]).isEmpty else { wait(.waitingSilence); return }
        guard !current.deferred else { wait(.busy); return }
        guard !handled.contains(current.key) else { wait(.duplicate); return }
        // A final ASR segment already includes endpoint silence. Requests with a
        // high response-needed score need only a short revision guard.
        let fast = score >= max(0.9, threshold)
        let quiet = fast ? min(timing.quiet, 0.15) : timing.quiet
        let interval = fast ? min(cooldown, 0.75) : cooldown
        let due = max(max(finalAt, lastActivityAt) + quiet,
                      lastTriggerAt.map { $0 + interval } ?? 0)
        let delay = due - Self.now
        if delay > 0 {
            wait(.cooldown)
            let epoch = generation
            dispatchTask = Task { [weak self] in
                do { try await Self.sleep(delay) } catch { return }
                guard !Task.isCancelled, let self, self.generation == epoch,
                      self.candidate?.id == current.id else { return }
                self.dispatchTask = nil
                self.attemptDispatch()
            }
            return
        }
        let epoch = generation
        dispatching = true
        var input = current.input
        input.trace = current.trace
        let accepted = onTrigger(input)
        dispatching = false
        guard generation == epoch else { return }
        if accepted {
            remember(current.key)
            lastTriggerAt = Self.now
            if candidate?.id == current.id {
                candidate = nil
                expiryTask?.cancel()
                expiryTask = nil
            }
            // A callback may synchronously submit a new turn; apply the cooldown.
            attemptDispatch()
        } else if candidate?.id == current.id {
            candidate?.deferred = true
            wait(.busy)
        }
    }
}

/// The latest response-needed score for the overlay's threshold meter. Kept apart from the
/// coordinator so a new score redraws only the meter. A score holds briefly, then falls to zero.
@MainActor final class LayaMeterStore: ObservableObject {
    @Published private(set) var score: Double = 0
    private var decay: Task<Void, Never>?
    let hold: TimeInterval

    init(hold: TimeInterval = 2.5) { self.hold = hold }

    func record(_ value: Double) {
        guard value.isFinite else { return }
        let clamped = min(1, max(0, value))
        if score != clamped { score = clamped }
        decay?.cancel()
        let delay = UInt64(max(0, hold) * 1_000_000_000)
        decay = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.score = 0
        }
    }

    func reset() {
        decay?.cancel(); decay = nil
        if score != 0 { score = 0 }
    }
}
