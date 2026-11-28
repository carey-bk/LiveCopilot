import XCTest
import Foundation
import SwiftUI
@testable import LiveCopilot

/// Counts the real coordinator-to-provider boundary, without an API key or audio capture.
private final class CountingLayaReasoning: ReasoningProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AnswerRequest] = []
    var hold = false
    var answerText = "Synthetic answer"
    private var waiting: AsyncThrowingStream<String, Error>.Continuation?
    func finishHeld() { lock.lock(); let value = waiting; waiting = nil; lock.unlock(); value?.finish() }
    var requests: [AnswerRequest] { lock.lock(); defer { lock.unlock() }; return recorded }
    func stream(_ request: AnswerRequest) -> AsyncThrowingStream<String, Error> {
        lock.lock(); recorded.append(request); lock.unlock()
        return AsyncThrowingStream { continuation in
            continuation.yield(answerText)
            if hold { lock.lock(); waiting = continuation; lock.unlock() }
            else { continuation.finish() }
        }
    }
}

final class LayaCoordinatorTests: XCTestCase {
    @MainActor func testSuppressedQuestionCanBeDeliveredAgainAfterOwnSpeech() async {
        var predictions = 0, answers = 0
        var events: [LayaGateEvent] = []
        let gate = LayaTriggerController(predict: { _, _ in predictions += 1; return 0.99 }, onTrigger: { _ in answers += 1; return true })
        gate.onEvent = { events.append($0) }
        gate.configure(enabled: true, threshold: 0.5, cooldown: 0)
        let question = LayaTriggerInput(text: "Please introduce your project", context: "", speaker: .them, isFinal: true, sourceID: "old")
        gate.setSpeaking(true, speaker: .you)
        gate.submit(question)
        await pause(0.25)
        XCTAssertEqual(predictions, 0)
        XCTAssertTrue(events.contains(.ownSpeech))
        gate.setSpeaking(false, speaker: .you)
        await pause(0.25)
        XCTAssertEqual(answers, 0, "Do not replay suppressed questions on silence alone")
        gate.submit(question)
        await pause(0.2)
        XCTAssertEqual(predictions, 0, "Old ASR replay must stay suppressed")
        var fresh = question; fresh.sourceID = "new"
        gate.submit(fresh)
        await pause(0.4)
        XCTAssertEqual(predictions, 1)
        XCTAssertEqual(answers, 1)
        gate.submit(question)
        await pause(0.2)
        XCTAssertEqual(answers, 1, "Actually handled questions must remain deduplicated")
        XCTAssertTrue(events.contains(.duplicate))
    }

    @MainActor func testRenderGateStatus() async throws {
        guard let path = ProcessInfo.processInfo.environment["LIVECOPILOT_UI_ACCEPTANCE"], !path.isEmpty, !path.hasPrefix("$(") else { throw XCTSkip("Opt-in UI rendering") }
        let root = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let app = make(CountingLayaReasoning())
        app.settings.language = .simplifiedChinese
        app.settings.background = .white
        await app.start()
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        final(app, text: "Please introduce your project", id: "blocked")
        let host = NSHostingView(rootView: OverlayView(coordinator: app))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host; window.orderFrontRegardless()
        await pause(0.4)
        host.layoutSubtreeIfNeeded(); window.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent("own-speech-block.png"))
        window.orderOut(nil)
        await app.shutdown()
    }

    func testDiagnosticCountersAreBoundedAndContainOnlyFixedEvents() {
        LayaGateDiagnostics.begin()
        for _ in 0..<50 { LayaGateDiagnostics.record(.inputReceived) }
        LayaGateDiagnostics.record(.ownSpeech)
        let report = LayaGateDiagnostics.snapshot()
        XCTAssertTrue(report.contains("inputReceived: 50"))
        XCTAssertTrue(report.contains("ownSpeech: 1"))
        let timeline = report.components(separatedBy: "Recent events (maximum 32):\n").last!
        XCTAssertEqual(timeline.components(separatedBy: "\n").filter { $0.contains("T") && $0.contains("Z ") }.count, 32)
        LayaGateDiagnostics.begin()
        XCTAssertTrue(LayaGateDiagnostics.snapshot().contains("inputReceived: 0"))
    }

    @MainActor func testPredictionFailureIsExplicit() async {
        var events: [LayaGateEvent] = []
        let gate = LayaTriggerController(predict: { _, _ in throw LayaRuntimeError.unavailable }, onTrigger: { _ in XCTFail("Must not dispatch"); return true })
        gate.onEvent = { events.append($0) }
        gate.configure(enabled: true)
        gate.submit(.init(text: "Synthetic private question", context: "", speaker: .them, isFinal: true))
        await pause(0.15)
        XCTAssertEqual(events.last, .failed)
        XCTAssertFalse(events.contains(.predictionCompleted))
    }

    @MainActor func testGateDiagnosticReasonsTrackRealBoundaries() async {
        var score = 0.95
        var events: [LayaGateEvent] = []
        let gate = LayaTriggerController(predict: { _, _ in score }, onTrigger: { _ in true })
        gate.onEvent = { events.append($0) }
        let question = LayaTriggerInput(text: "Explain caching", context: "", speaker: .them, isFinal: false)
        gate.submit(question)
        XCTAssertEqual(events.last, .disabled)
        gate.configure(enabled: true)
        gate.submit(question)
        await pause(0.15)
        XCTAssertTrue(events.contains(.predictionStarted))
        XCTAssertTrue(events.contains(.predictionCompleted))
        XCTAssertEqual(events.last, .waitingFinal)
        gate.setSpeaking(true, speaker: .them)
        gate.submit(.init(text: question.text, context: "", speaker: .them, isFinal: true))
        XCTAssertEqual(events.last, .waitingSilence)
        gate.reset(); score = 0.1
        gate.submit(.init(text: "A different question", context: "", speaker: .them, isFinal: true))
        await pause(0.15)
        XCTAssertEqual(events.last, .belowThreshold)
        gate.reset()
        XCTAssertEqual(events.filter { $0 == .predictionStarted }.count, 2)
        XCTAssertEqual(events.filter { $0 == .predictionCompleted }.count, 2)
    }

    @MainActor func testCoordinatorExposesOwnSpeechBlockAndRecoversOnFreshQuestion() async {
        let reasoning = CountingLayaReasoning(), app = make(reasoning)
        await app.start()
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        final(app, text: "Explain how caches work", id: "suppressed")
        await pause(0.2)
        XCTAssertEqual(app.layaGateStatus, .ownSpeech)
        XCTAssertNil(app.layaLastScore)
        XCTAssertTrue(reasoning.requests.isEmpty)
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        final(app, text: "Explain how caches work", id: "fresh", offset: 6000)
        await pause(0.7)
        XCTAssertEqual(reasoning.requests.count, 1)
        XCTAssertEqual(app.layaGateStatus, .dispatched)
        await app.shutdown()
    }

    @MainActor func testRawRequestAndRollingHistoryReachModelButAnswerKeepsReadableContext() async throws {
        let reasoning = CountingLayaReasoning()
        var inputs: [(String, String)] = []
        let app = make(reasoning) { text, context in
            inputs.append((text, context))
            // This verifies transport and scheduling only, not real model accuracy.
            return text == "第一个项目仔细讲一下吧" ? 0.95 : 0.1
        }
        await app.start()
        final(app, text: "我有三个项目：检索、语音和数据分析。", id: "history", speaker: .you)
        final(app, text: "第一个项目仔细讲一下吧", id: "request", offset: 3000)
        await pause(0.8)
        XCTAssertEqual(inputs.count, 1, "One semantic inference, without punctuation or sentence variants")
        XCTAssertEqual(inputs.first?.0, "第一个项目仔细讲一下吧")
        let modelContext = try XCTUnwrap(inputs.first?.1)
        XCTAssertTrue(modelContext.contains("recentTurns"))
        XCTAssertTrue(modelContext.contains("我有三个项目"))
        XCTAssertFalse(modelContext.contains("第一个项目仔细讲一下吧"))
        let request = try XCTUnwrap(reasoning.requests.first)
        XCTAssertTrue(request.conversation.contains("我有三个项目"))
        XCTAssertFalse(request.conversation.contains("recentTurns"), "Model-only context schema must not leak into the answer prompt")
        final(app, text: "第一个项目仔细讲一下吧", id: "request", offset: 3000)
        await pause(0.1)
        XCTAssertEqual(reasoning.requests.count, 1)
        await app.shutdown()
    }

    func testContinuousQueueTurnsRevisionAndMigration() throws {
        var queue = QuestionCoordinator()
        let now = Date()
        @discardableResult
        func add(_ text: String, _ seconds: Double, _ source: String, turn: Bool = false, previous: String? = nil) -> QuestionCoordinator.Outcome {
            queue.enqueue(query: text, context: "", speaker: .them, delegationID: nil, trace: nil,
                          sourceID: source, continuesTurn: turn, previousQuery: previous, now: now.addingTimeInterval(seconds))
        }
        add("Why use RAG?", 0, "a")
        XCTAssertEqual(queue.take(now: now)?.query, "Why use RAG?", "The first question never waits")
        // A new turn stays separate, even when the words are related.
        add("Compared to vector search, what are its benefits?", 1, "b")
        XCTAssertEqual(queue.pending[0].query, "Compared to vector search, what are its benefits?")
        add("Compared to vector search, what are its limitations?", 1.1, "b")
        XCTAssertEqual(queue.pending.count, 1, "ASR revision must not add a request")
        XCTAssertTrue(queue.pending[0].query.contains("limitations"))
        XCTAssertEqual(add("Compared to vector search, what are its limitations?", 1.2, "z"), .duplicate)
        add("What is your salary expectation?", 2, "c")
        XCTAssertEqual(queue.pending.count, 2)
        add("Describe a conflict", 3, "e"); add("Explain TCP", 4, "f")
        XCTAssertEqual(queue.pending.count, 3); XCTAssertEqual(queue.droppedCount, 1)
        XCTAssertNil(queue.take(now: now.addingTimeInterval(35)), "Stale questions expire")
        // Same turn, nothing started: the addition joins the waiting question, whatever its words.
        queue.clear(); add("你介绍一下自己", 0, "a")
        guard case .queued(_, let merged) = add("另外你为什么离职？", 1, "b", turn: true) else { return XCTFail() }
        XCTAssertTrue(merged); XCTAssertEqual(queue.pending.count, 1)
        XCTAssertEqual(queue.pending[0].query, "你介绍一下自己\n另外你为什么离职？")
        add("另外你为什么想离职？", 1.2, "b")
        XCTAssertEqual(queue.pending[0].query, "你介绍一下自己\n另外你为什么想离职？", "A revision keeps the merged first part")
        // Same turn, first question already answering: the caller passes it as previousQuery.
        queue.clear(); add("Why use RAG?", 0, "a"); _ = queue.take(now: now)
        add("And how does it scale?", 1, "b", turn: true, previous: "Why use RAG?")
        XCTAssertEqual(queue.pending.map(\.query), ["Why use RAG?\nAnd how does it scale?"])
        // Separate turn ignores previousQuery.
        queue.clear(); add("Why use RAG?", 0, "a"); _ = queue.take(now: now)
        guard case .queued(_, false) = add("And how does it scale?", 1, "b", previous: "Why use RAG?") else { return XCTFail() }
        // Settings: two options; saved values from earlier versions map onto them.
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).continuousQuestionPolicy, .update)
        for (saved, expected) in [("fast", ContinuousQuestionPolicy.separate), ("smart", .update), ("complete", .update), ("separate", .separate), ("update", .update), ("unknown", .update)] {
            let data = try JSONSerialization.data(withJSONObject: ["continuousQuestionPolicy": saved])
            XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: data).continuousQuestionPolicy, expected, saved)
        }
        var settings = AppSettings(); settings.continuousQuestionPolicy = .separate
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)).continuousQuestionPolicy, .separate)
    }
    /// Same turn: the other side adds to its question while the first answer streams.
    @MainActor func testAdditionBeforeYouSpeakUpdatesTheRunningAnswer() async {
        let reasoning = CountingLayaReasoning(); reasoning.hold = true
        let app = make(reasoning); await app.start()
        XCTAssertEqual(app.settings.continuousQuestionPolicy, .update)
        final(app, text: "Why use RAG?", id: "a")
        await pause(1)
        let firstID = app.selectedAnswerID
        final(app, text: "And how would you scale it?", id: "b", offset: 2000)
        await pause(1)
        XCTAssertEqual(reasoning.requests.count, 2, "The running answer stops and the combined question starts")
        XCTAssertEqual(reasoning.requests[1].query.question, "Why use RAG? And how would you scale it?")
        XCTAssertTrue(reasoning.requests[1].recentAnswers.isEmpty, "An unfinished answer is not context")
        let first = app.answers.first { $0.id == firstID }
        XCTAssertEqual(first?.store.state, .interrupted)
        XCTAssertNotNil(first?.store.warning, "The replaced answer says where it went")
        XCTAssertNotEqual(app.selectedAnswerID, firstID, "The combined answer takes the foreground")
        XCTAssertEqual(app.answers.last?.merged, true)
        XCTAssertEqual(app.answers.count, 2, "The replaced answer stays in history")
        reasoning.hold = false; reasoning.finishHeld(); await pause(0.3)
        XCTAssertEqual(reasoning.requests.count, 2)
        await app.shutdown()
    }
    /// Same turn after the first answer finished: it is written again, still carrying that answer.
    @MainActor func testAdditionAfterAnswerFinishedUpdatesItAndKeepsItAsContext() async {
        let reasoning = CountingLayaReasoning()
        reasoning.answerText = "## 建议回答\n我从零**自建社群 160+ 用户沉淀**。"
        let app = make(reasoning); await app.start()
        final(app, text: "谈谈你的社群运营经历", id: "q1")
        await pause(1)
        let firstID = app.selectedAnswerID
        XCTAssertEqual(app.answers.first?.store.state, .completed)
        final(app, text: "你怎么实现的 160+ 这个数字", id: "q2", offset: 6000)
        await pause(1)
        XCTAssertEqual(reasoning.requests.count, 2)
        let second = reasoning.requests[1]
        XCTAssertEqual(second.query.question, "谈谈你的社群运营经历 你怎么实现的 160+ 这个数字")
        XCTAssertTrue(second.input.contains("自建社群 160+ 用户沉淀"), "A shown answer may have been said; it stays context")
        XCTAssertEqual(app.answers.first { $0.id == firstID }?.store.state, .completed)
        XCTAssertNotNil(app.answers.first { $0.id == firstID }?.store.warning)
        XCTAssertNotEqual(app.selectedAnswerID, firstID)
        await app.shutdown()
    }
    /// You spoke: the next question is a new turn and builds on the previous answer.
    @MainActor func testQuestionAfterYouSpeakIsANewAnswer() async {
        let reasoning = CountingLayaReasoning()
        reasoning.answerText = "## 建议回答\n我从零**自建社群 160+ 用户沉淀**。"
        let app = make(reasoning); await app.start()
        final(app, text: "谈谈你的社群运营经历", id: "q1")
        await pause(1)
        let firstID = app.selectedAnswerID
        final(app, text: "我从零自建社群，沉淀了一百六十多个用户。", id: "me", speaker: .you, offset: 3000)
        await pause(0.3)
        final(app, text: "你怎么实现的 160+ 这个数字", id: "q2", offset: 6000)
        await pause(1)
        XCTAssertEqual(reasoning.requests.count, 2)
        let second = reasoning.requests[1]
        XCTAssertEqual(second.query.question, "你怎么实现的 160+ 这个数字")
        XCTAssertEqual(second.recentAnswers.map(\.question), ["谈谈你的社群运营经历"])
        XCTAssertNil(app.answers.first { $0.id == firstID }?.store.warning)
        XCTAssertEqual(app.answers.last?.merged, false)
        await app.shutdown()
    }
    /// A finished answer left alone past the quiet window starts a new turn.
    @MainActor func testQuestionLongAfterTheAnswerIsANewAnswer() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning); await app.start()
        app.turnQuietSeconds = 0.3
        final(app, text: "Why use RAG?", id: "a")
        await pause(1)
        final(app, text: "And how would you scale it?", id: "b", offset: 4000)
        await pause(1)
        XCTAssertEqual(reasoning.requests.map(\.query.question), ["Why use RAG?", "And how would you scale it?"])
        await app.shutdown()
    }
    /// "Answer separately" never merges, even within one turn.
    @MainActor func testSeparatePolicyNeverMerges() async {
        let reasoning = CountingLayaReasoning(); reasoning.hold = true
        let app = make(reasoning); await app.start()
        app.settings.continuousQuestionPolicy = .separate
        final(app, text: "Why use RAG?", id: "a")
        await pause(1)
        final(app, text: "And how would you scale it?", id: "b", offset: 2000)
        await pause(1)
        XCTAssertEqual(reasoning.requests.count, 1, "The running answer continues")
        reasoning.hold = false; reasoning.finishHeld(); await pause(0.5)
        XCTAssertEqual(reasoning.requests.map(\.query.question), ["Why use RAG?", "And how would you scale it?"])
        XCTAssertFalse(app.answers.contains(where: \.merged))
        await app.shutdown()
    }
    /// In person every voice is one microphone: only the gap between questions decides.
    @MainActor func testInPersonTurnUsesTheGapOnly() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning); await app.start()
        app.roomTurnSeconds = 1.5
        final(app, text: "谈谈你的项目经历", id: "a", speaker: .room)
        await pause(1)
        final(app, text: "重点讲讲你负责的部分", id: "b", speaker: .room, offset: 2000)
        await pause(1)
        XCTAssertEqual(reasoning.requests.last?.query.question, "谈谈你的项目经历 重点讲讲你负责的部分", "Within the gap: merged")
        await pause(1.6)
        final(app, text: "你为什么想换工作", id: "c", speaker: .room, offset: 9000)
        await pause(1)
        XCTAssertEqual(reasoning.requests.last?.query.question, "你为什么想换工作", "After the gap: a new answer")
        await app.shutdown()
    }
    @MainActor func testContinuousQuestionsPreserveForegroundAndAllowNavigation() async {
        let reasoning = CountingLayaReasoning(); reasoning.hold = true
        let app = make(reasoning); await app.start()
        app.settings.continuousQuestionPolicy = .separate
        final(app, text: "Why use RAG?", id: "a")
        await pause(1)
        let firstID = app.selectedAnswerID
        XCTAssertEqual(app.suggestion.question, "Why use RAG?")
        XCTAssertFalse(app.suggestion.text.isEmpty)
        final(app, text: "Compared to vector search, what are its benefits?", id: "b", offset: 2000)
        await pause(1)
        XCTAssertEqual(reasoning.requests.count, 1, "Must not cancel the streaming first answer")
        XCTAssertEqual(app.queuedQuestionCount, 1)
        reasoning.hold = false; reasoning.finishHeld(); await pause(0.3)
        XCTAssertEqual(reasoning.requests.count, 2)
        XCTAssertEqual(app.selectedAnswerID, firstID)
        XCTAssertEqual(app.suggestion.question, "Why use RAG?")
        XCTAssertEqual(app.unreadAnswerCount, 1)
        app.showNextAnswer()
        XCTAssertTrue(app.suggestion.question.contains("benefits"))
        // The first question was already being answered, so the follow-up is not merged into it;
        // it is answered next with the first answer as context.
        XCTAssertFalse(app.suggestion.question.contains("Why use RAG?"))
        XCTAssertEqual(reasoning.requests[1].recentAnswers.map(\.question), ["Why use RAG?"])
        if app.answers.count == 2 { XCTAssertNotEqual(app.answers[0].questionID, app.answers[1].questionID) }
        if let id = app.previousAnswerID { app.selectAnswer(id) }
        XCTAssertEqual(app.selectedAnswerID, firstID)
        await app.shutdown()
    }
    @MainActor func testManualPriorityAndTimeoutDoNotOverwriteSelectedHistory() async {
        let reasoning = CountingLayaReasoning(); reasoning.hold = true
        let app = make(reasoning); await app.start()
        app.askText("Manual first")
        await pause(0.1)
        let firstID = app.selectedAnswerID!
        app.answerTimeoutSeconds = 0.15
        app.askText("Manual priority")
        await pause(0.1)
        app.selectAnswer(firstID)
        await pause(0.2)
        XCTAssertEqual(app.suggestion.question, "Manual first")
        XCTAssertFalse(app.answerIsRunning)
        XCTAssertNotNil(app.answers.last?.store.error)
        reasoning.finishHeld(); await pause(0.1)
        XCTAssertEqual(app.suggestion.question, "Manual first")
        XCTAssertEqual(app.answers.count, 2)
        await app.shutdown()
    }
    @MainActor func testStableASRRevisionDoesNotCreateSecondPaidRequest() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning); await app.start()
        final(app, text: "Could you explain retrieval design?", id: "same")
        await pause(1)
        final(app, text: "Could you explain retrieval system design?", id: "same")
        await pause(1)
        XCTAssertEqual(reasoning.requests.count, 1)
        XCTAssertEqual(app.answers.count, 1)
        await app.shutdown()
    }
    @MainActor func testFirstAnswerLatencyAndIndependentQuestion() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning); await app.start()
        // Two questions with nothing said in between would be one turn; this checks them as separate answers.
        app.settings.continuousQuestionPolicy = .separate
        let start = Date()
        final(app, text: "Could you explain the caching policy?", id: "latency-a")
        while reasoning.requests.isEmpty && Date().timeIntervalSince(start) < 1 { await pause(0.01) }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertFalse(reasoning.requests.isEmpty)
        XCTAssertLessThan(elapsed, 0.8, "Smart mode must not add the 3-second merge window to the first answer")
        print("JEV_FIRST_DISPATCH_MS=\(Int(elapsed * 1000))")
        await pause(1)
        final(app, text: "What is your salary expectation?", id: "latency-b", offset: 2500)
        await pause(0.8)
        XCTAssertEqual(app.answers.count, 2)
        XCTAssertEqual(app.answers.last?.store.question, "What is your salary expectation?")
        XCTAssertEqual(app.suggestion.question, "Could you explain the caching policy?")
        await app.shutdown()
    }
    @MainActor func testConversationWindowFitsEmptyShortAndStreamingAnswers() async throws {
        let reasoning = CountingLayaReasoning(); reasoning.answerText = "A short answer."; reasoning.hold = true
        let app = make(reasoning); app.settings.language = .simplifiedChinese
        app.settings.background = .white; app.settings.overlayEdgeHide = false
        var panel: OverlayWindow?
        let view = OverlayView(coordinator: app, onContentHeight: { height in
            DispatchQueue.main.async { panel?.contentHeightChanged(height) }
        }, onMinimumHeight: { height in
            DispatchQueue.main.async { panel?.minimumContentHeightChanged(height) }
        })
        panel = OverlayWindow(rootView: view)
        let window = try XCTUnwrap(panel)
        window.configure(autoHeight: true, edgeHide: false)
        window.setCaptureExcluded(false)
        window.orderFrontRegardless()
        defer { window.close(); panel = nil }
        let saveSnapshots = ProcessInfo.processInfo.environment["LIVECOPILOT_SAVE_QA_SNAPSHOTS"] == "1"
        let root = saveSnapshots ? URL(fileURLWithPath: "/tmp/overlay-content-fit-qa") : FileManager.default.temporaryDirectory.appendingPathComponent("overlay-content-fit-qa-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { if !saveSnapshots { try? FileManager.default.removeItem(at: root) } }
        func snapshot(_ name: String) throws {
            let host = try XCTUnwrap(window.contentView)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent(name + ".png"))
        }
        await pause(0.4)
        let emptyHeight = window.frame.height, top = window.frame.maxY
        XCTAssertLessThan(emptyHeight, 500, "Empty conversation must not reserve the former 680-point window")
        try snapshot("empty")
        app.askText("Explain caching")
        await pause(0.4)
        let shortHeight = window.frame.height
        XCTAssertGreaterThan(shortHeight, emptyHeight)
        XCTAssertLessThan(shortHeight, 620, "Short answers should use their measured height")
        XCTAssertEqual(window.frame.maxY, top, accuracy: 1, "Composer stays anchored to the same top edge")
        try snapshot("short")
        let answer = try XCTUnwrap(app.answers.first)
        answer.store.appendDelta(String(repeating: "\nA longer streaming answer for layout verification.", count: 100))
        await pause(0.5)
        let longHeight = window.frame.height
        XCTAssertGreaterThan(longHeight, shortHeight)
        XCTAssertLessThanOrEqual(longHeight, (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900, "Grows only as far as the screen")
        XCTAssertEqual(window.frame.maxY, top, accuracy: 1)
        try snapshot("long")
        await app.resetConversation(); await pause(0.4)
        // Under a loaded test host the throttled resize can land later; wait for it, bounded.
        for _ in 0..<16 where abs(window.frame.height - emptyHeight) > 2 { await pause(0.1) }
        XCTAssertEqual(window.frame.height, emptyHeight, accuracy: 2, "Reset must shrink to the empty content again")
        let manualHeight = emptyHeight + 80
        window.setFrame(NSRect(x: window.frame.minX, y: top - manualHeight, width: window.frame.width, height: manualHeight), display: true)
        window.userFinishedResize(vertical: true)
        app.askText("Explain a queue"); await pause(0.4)
        XCTAssertEqual(window.frame.height, manualHeight, accuracy: 1, "Explicit manual sizing remains respected")
        reasoning.finishHeld(); await app.shutdown()
    }
    @MainActor func testRenderProtectedAnswer() async throws {
        let explicitOutput = ProcessInfo.processInfo.environment["JEV_QA_OUTPUT"]
        let saveSnapshots = explicitOutput != nil || ProcessInfo.processInfo.environment["LIVECOPILOT_SAVE_QA_SNAPSHOTS"] == "1"
        let root = saveSnapshots ? URL(fileURLWithPath: explicitOutput ?? "/tmp/jev-answer-qa") : FileManager.default.temporaryDirectory.appendingPathComponent("jev-answer-qa-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { if !saveSnapshots { try? FileManager.default.removeItem(at: root) } }
        let reasoning = CountingLayaReasoning()
        reasoning.answerText = "建议回答\n我会结合关键词匹配与语义检索，提高专业术语问题的召回效果。\nI combine keyword matching with semantic retrieval to improve recall for technical questions.\n\n证据与说明\n这是用于界面验证的合成回答，不代表实际模型输出。"
        let app = make(reasoning); await app.start()
        final(app, text: "为什么使用 RAG？", id: "visual-a")
        await pause(1)
        final(app, text: "相比传统向量检索，它有什么优势？", id: "visual-b", offset: 2000)
        await pause(1)
        for language in [AppLanguage.simplifiedChinese, .english] {
            app.settings.language = language
            for width in [460.0, 680.0] {
                let host = NSHostingView(rootView: OverlayView(coordinator: app))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 680), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host; host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent("overlay-\(language.rawValue)-\(Int(width)).png"))
                window.contentView = nil
            }
        }
        await app.shutdown()
    }
    func testScrollFollowDoesNotJumpWhileReadingHistory() {
        var scroll = ConversationScrollState()
        scroll.observe(offset: 500, distanceToBottom: 0)
        XCTAssertTrue(scroll.followsLatest)
        scroll.observe(offset: 500, distanceToBottom: 400) // new text grows below
        XCTAssertTrue(scroll.followsLatest)
        scroll.observe(offset: 200, distanceToBottom: 700) // user scrolls up
        XCTAssertFalse(scroll.followsLatest)
        scroll.observe(offset: 200, distanceToBottom: 1000)
        XCTAssertFalse(scroll.followsLatest)
        scroll.observe(offset: 1200, distanceToBottom: 0)
        XCTAssertTrue(scroll.followsLatest)
        XCTAssertTrue(AnswerMessageView.isEvidence("Evidence & notes"))
        XCTAssertTrue(AnswerMessageView.isEvidence("证据与说明"))
        XCTAssertFalse(AnswerMessageView.isEvidence("Suggested answer"))
        var resizing = ConversationScrollState()
        resizing.observe(offset: 500, distanceToBottom: 0, viewportHeight: 200)
        resizing.observe(offset: 350, distanceToBottom: 150, viewportHeight: 350)
        XCTAssertTrue(resizing.followsLatest, "Growing the viewport is not a user scrolling upward")
        resizing.observe(offset: 200, distanceToBottom: 300, viewportHeight: 350)
        XCTAssertFalse(resizing.followsLatest)
        resizing.observe(offset: 100, distanceToBottom: 300, viewportHeight: 450)
        XCTAssertFalse(resizing.followsLatest, "Resizing must also preserve the user's history-reading position")
    }
    @MainActor func testTranscriptDraftSaveReloadExportAndDelete() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        let start = Date()
        let line = TranscriptLine(speaker: .them, at: start, content: "请解释 RAG。Please explain RAG.")
        XCTAssertNil(store.save(lines: [], startedAt: start))
        let record = try XCTUnwrap(store.save(lines: [line], startedAt: start))
        let draft = root.appendingPathComponent(record.id.uuidString + ".txt")
        XCTAssertEqual(try String(contentsOf: draft, encoding: .utf8), record.transcriptDocument)
        let reloaded = SessionStore(root: root)
        XCTAssertEqual(reloaded.sessions.count, 1)
        let exported = root.appendingPathComponent("export.txt")
        try reloaded.export(record, to: exported)
        XCTAssertTrue(try String(contentsOf: exported, encoding: .utf8).contains(line.content))
        reloaded.delete(record)
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.path))
        XCTAssertTrue(SessionStore(root: root).sessions.isEmpty)
    }
    @MainActor func testStylePreferencesReachAutomaticAndManualRequests() async throws {
        var defaults = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(defaults.answerTranslationEnabled); XCTAssertEqual(defaults.additionalAnswerInstructions, "")
        defaults.answerTranslationEnabled = true; defaults.answerTranslationLanguages = [.japanese, .english]
        defaults.additionalAnswerInstructions = "Use short sentences."
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(defaults))
        XCTAssertTrue(decoded.answerTranslationEnabled); XCTAssertEqual(decoded.answerTranslationLanguages, [.japanese, .english])
        XCTAssertEqual(decoded.additionalAnswerInstructions, defaults.additionalAnswerInstructions)
        let reasoning = CountingLayaReasoning(); let app = make(reasoning)
        app.settings.answerTranslationEnabled = true; app.settings.answerTranslationLanguages = [.japanese, .english]
        app.settings.additionalAnswerInstructions = defaults.additionalAnswerInstructions
        await app.start()
        final(app, text: "Could you explain retrieval design?")
        await pause(0.7)
        app.askText("Explain a cache")
        await pause(0.2)
        XCTAssertEqual(reasoning.requests.count, 2)
        for request in reasoning.requests {
            XCTAssertTrue(request.instructions.contains("one line per translation, in this order: Japanese, English"))
            XCTAssertTrue(request.instructions.contains("Use short sentences."))
        }
        XCTAssertEqual(app.answers.count, 2)
        XCTAssertTrue(app.answers[0].automatic); XCTAssertFalse(app.answers[1].automatic)
        XCTAssertEqual(app.answers[0].store.state, .completed)
        await app.stop()
        XCTAssertTrue(app.sessions.sessions.contains { $0.plainText.contains("retrieval design") })
        await app.shutdown()
    }
    func testThresholdDetentsDefaultAndPersistence() throws {
        XCTAssertEqual(JevThreshold.values, [0.65, 0.75, 0.80, 0.85, 0.90])
        XCTAssertEqual(AppSettings().layaThreshold, 0.80, "New installs default to 0.80")
        XCTAssertEqual(JevThreshold.snapped(0.83), 0.85)
        XCTAssertEqual(JevThreshold.snapped(0.99), 0.90)
        XCTAssertEqual(JevThreshold.snapped(.nan), 0.80)
        XCTAssertEqual(JevThreshold.index(0.65), 0); XCTAssertEqual(JevThreshold.index(0.90), 4)
        XCTAssertEqual(JevThreshold.text(0.9), "0.90")
        for value in JevThreshold.values {
            var settings = AppSettings(); settings.layaThreshold = value
            let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
            XCTAssertEqual(restored.layaThreshold, value)
        }
        // Values saved by older builds move to the nearest detent.
        for (saved, expected) in [(0.50, 0.65), (0.65, 0.65), (0.80, 0.80), (0.90, 0.90), (0.95, 0.90)] {
            let data = try JSONSerialization.data(withJSONObject: ["layaThreshold": saved])
            XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: data).layaThreshold, expected)
        }
        XCTAssertFalse(LayaTriggerDecision.evaluate(score: 0.78, threshold: 0.80).shouldTrigger)
        XCTAssertTrue(LayaTriggerDecision.evaluate(score: 0.78, threshold: 0.75).shouldTrigger)
    }
    @MainActor func testRenderCompactJevSettingsPreservesExistingThreshold() async throws {
        let saveSnapshots = ProcessInfo.processInfo.environment["LIVECOPILOT_SAVE_QA_SNAPSHOTS"] == "1"
        let root = saveSnapshots ? URL(fileURLWithPath: "/tmp/jev-settings-qa") : FileManager.default.temporaryDirectory.appendingPathComponent("jev-settings-qa-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { if !saveSnapshots { try? FileManager.default.removeItem(at: root) } }
        let app = make(CountingLayaReasoning())
        app.settings.layaThreshold = 0.83
        for language in [AppLanguage.simplifiedChinese, .english] {
            app.settings.language = language
            for (width, height) in [(860, 680), (820, 610)] {
                // Include the extra cloud-engine status at the smallest supported view size.
                app.settings.listeningService = width == 820 ? .openAI : .paraformer
                let host = NSHostingView(rootView: SettingsView(coordinator: app, initialPage: .services, initialServiceRole: 1))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host; host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent("jev-\(language.rawValue)-\(width)x\(height).png"))
                XCTAssertEqual(app.settings.layaThreshold, 0.83, "Displaying a preset must not quantize an existing saved setting")
                window.contentView = nil
            }
        }
        await app.shutdown()
    }
    @MainActor func testRenderSettingsPages() async throws {
        let saveSnapshots = ProcessInfo.processInfo.environment["LIVECOPILOT_SAVE_QA_SNAPSHOTS"] == "1"
        let root = saveSnapshots ? URL(fileURLWithPath: "/tmp/jev-answer-qa") : FileManager.default.temporaryDirectory.appendingPathComponent("jev-settings-pages-qa-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { if !saveSnapshots { try? FileManager.default.removeItem(at: root) } }
        let app = make(CountingLayaReasoning()); app.settings.language = .simplifiedChinese
        for (name, page, role) in [("general", SettingsPage.general, 0), ("history", .history, 0), ("analysis", .services, 3), ("jev", .services, 1)] {
            let host = NSHostingView(rootView: SettingsView(coordinator: app, initialPage: page, initialServiceRole: role))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host; host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent("settings-" + name + ".png"))
            window.contentView = nil
        }
        await app.shutdown()
    }
    @MainActor func testFreshConversationArchivesTranscriptBeforeClearing() async {
        let app = make(CountingLayaReasoning()); await app.start()
        let text = "Unique round " + UUID().uuidString
        final(app, text: text)
        await app.resetConversation()
        XCTAssertTrue(app.sessions.sessions.contains { $0.plainText.contains(text) })
        XCTAssertTrue(app.transcript.lines.isEmpty)
        XCTAssertTrue(app.answers.isEmpty)
        XCTAssertTrue(app.isRunning)
        await app.shutdown()
    }
    // MARK: Remote-mode speaker echo (synthetic energy frames; no recordings)

    /// Feeds `seconds` of far-end audio ending now, with `mic` as the microphone signal.
    @MainActor private func feedEcho(_ app: AppCoordinator, far: [Float], mic: [Float]) {
        let seconds = Double(max(far.count, mic.count)) / SyntheticTalk.rate
        SyntheticTalk.feed(app.echo, system: far, mic: mic, base: ProcessInfo.processInfo.systemUptime - seconds)
    }

    @MainActor func testSpeakerEchoOnTheMicrophoneNeitherRetiresTheQuestionNorAppearsAsYou() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning)
        await app.start()
        let far = SyntheticTalk.speech(seed: 1, seconds: 4)
        // Speakers replay the far end into the microphone ~120 ms later at about -20 dB.
        feedEcho(app, far: far, mic: SyntheticTalk.echo(far, delay: 0.12, gain: 0.1, count: far.count))
        app.receiveMockEvent(.speechActivity(true), speaker: .them)
        app.receiveMockEvent(.partialTranscript("Please introduce your"), speaker: .them)
        // The replay's early events arrive before the far end's final, as they did in the report.
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        app.receiveMockEvent(.partialTranscript("Please introduce your"), speaker: .you)
        await pause(0.45)
        XCTAssertEqual(app.echo.snapshot.heldTurns, 1, "replayed speech is held, not treated as the user's")
        XCTAssertFalse([.ownSpeech, .ownTranscript].contains(app.layaGateStatus), "the far end's question must stay pending")
        XCTAssertTrue(app.transcript.partialYou.isEmpty, "echo preview must not be shown as You")
        app.receiveMockEvent(.speechActivity(false), speaker: .them)
        final(app, text: "Please introduce your most recent project", id: "them")
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        // Recognized differently and segmented separately from the far end's final.
        final(app, text: "please introduce your most recent projects", id: "you-echo", speaker: .you, offset: 200)
        await pause(1.0)
        XCTAssertEqual(reasoning.requests.count, 1, "the far end's question must still be answered")
        XCTAssertFalse(app.transcript.lines.contains { $0.speaker == .you })
        XCTAssertNotEqual(app.layaGateStatus, .ownTranscript)
        XCTAssertEqual(app.echo.snapshot.heldTurns, 1)
        XCTAssertEqual(app.echo.snapshot.confirmedTurns, 0)
        XCTAssertEqual(app.echo.snapshot.ignoredFinals, 1)
        await app.shutdown()
    }

    @MainActor func testRealBargeInOverSpeakerEchoStillInterruptsAndIsTranscribed() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning)
        await app.start()
        let far = SyntheticTalk.speech(seed: 1, seconds: 4)
        var mic = SyntheticTalk.echo(far, delay: 0.12, gain: 0.1, count: far.count)
        // The user starts talking over the far end 1.5 s before these events, louder than the replay.
        let own = SyntheticTalk.speech(seed: 2, seconds: 1.5)
        for i in own.indices { mic[Int(2.5 * SyntheticTalk.rate) + i] += own[i] }
        feedEcho(app, far: far, mic: mic)
        app.receiveMockEvent(.speechActivity(true), speaker: .them)
        app.receiveMockEvent(.partialTranscript("Please introduce your"), speaker: .them)
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        XCTAssertTrue([.ownSpeech, .predicting].contains(app.layaGateStatus), "real double talk is taken as the user at once, without dropping their question")
        final(app, text: "Please introduce your most recent project", id: "them")
        app.receiveMockEvent(.speechActivity(false), speaker: .them)
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        final(app, text: "Sorry, may I answer the previous one first", id: "you", speaker: .you)
        await pause(1.0)
        // Talking over the other side no longer retires its question; its score decides.
        XCTAssertEqual(reasoning.requests.count, 1, "the question the user talked over is still answered")
        XCTAssertTrue(app.transcript.lines.contains { $0.speaker == .you })
        XCTAssertEqual(app.echo.snapshot.ignoredFinals, 0)
        await app.shutdown()
    }

    @MainActor func testRepeatingTheFarEndsWordsAfterItStopsIsStillYourSpeech() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning)
        await app.start()
        let text = "Please introduce your most recent project"
        final(app, text: text, id: "them")
        await pause(0.6)
        XCTAssertEqual(reasoning.requests.count, 1)
        // The far end is silent now; the user quotes it word for word.
        let own = SyntheticTalk.speech(seed: 4, seconds: 2)
        feedEcho(app, far: [Float](repeating: 0, count: own.count), mic: own)
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        final(app, text: text, id: "you", speaker: .you, offset: 3000)
        await pause(0.3)
        XCTAssertEqual(app.transcript.lines.filter { $0.speaker == .you }.count, 1, "identical text alone must never discard own speech")
        XCTAssertEqual(app.echo.snapshot.ignoredFinals, 0)
        XCTAssertEqual(app.echo.snapshot.unclearFinals, 0, "a silent far end is clear evidence of own speech")
        await app.shutdown()
    }

    /// Independent audio is not proof of replay, even when the user quotes the far end.
    @MainActor func testIndependentRepeatedWordsAreNotDeletedAsEcho() async {
        let app = make(CountingLayaReasoning())
        await app.start()
        let question = "Please introduce your recent project"
        feedEcho(app, far: SyntheticTalk.speech(seed: 1, seconds: 4), mic: SyntheticTalk.speech(seed: 5, seconds: 4, level: 0.1))
        app.receiveMockEvent(.partialTranscript(question), speaker: .them)
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        app.receiveMockEvent(.partialTranscript("your recent project"), speaker: .you)
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        final(app, text: "your recent project", id: "own-quote", speaker: .you)
        XCTAssertTrue(app.transcript.lines.contains { $0.speaker == .you && $0.content.contains("your recent project") })
        XCTAssertEqual(app.echo.snapshot.ignoredFinals, 0)
        await app.shutdown()
    }

    /// Hardware report (2.13 review): early in a session, before any echo path was learned, the
    /// speakers' replay of a long far-end sentence was kept as You (similarity 0.76, own 0 ms).
    /// A long final repeating the far end with no own-voice frame is replay; with own voice, or
    /// short, it is kept as before.
    @MainActor func testLongReplayWithoutOwnVoiceIsDroppedBeforeEchoPathIsLearned() async {
        let question = "你好欢迎参加今天的面试先请你用两分钟做一个自我介绍重点讲讲你最近做的一个项目"
        let replay = "今天的面试用两分钟做一个自我介绍重点讲讲你最近做的一个项目"
        for farActive in [true, false] {
            let app = make(CountingLayaReasoning())
            await app.start()
            let far = SyntheticTalk.speech(seed: 1, seconds: 4)
            let silence = [Float](repeating: 0, count: far.count)
            feedEcho(app, far: farActive ? far : silence, mic: silence)
            final(app, text: question, id: "them")
            app.receiveMockEvent(.speechActivity(true), speaker: .you)
            app.receiveMockEvent(.speechActivity(false), speaker: .you)
            final(app, text: replay, id: "you-replay", speaker: .you, offset: 1200)
            await pause(0.2)
            XCTAssertFalse(app.transcript.lines.contains { $0.speaker == .you }, "far active \(farActive): replay kept as You")
            XCTAssertEqual(app.echo.snapshot.ignoredFinals, 1)
            await app.shutdown()
        }
        // A short acknowledgement that repeats the far end stays: too little text to call it replay.
        let app = make(CountingLayaReasoning())
        await app.start()
        let far = SyntheticTalk.speech(seed: 1, seconds: 4)
        feedEcho(app, far: far, mic: [Float](repeating: 0, count: far.count))
        final(app, text: "好的，可以", id: "them")
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        final(app, text: "好的，可以", id: "you-ack", speaker: .you, offset: 1200)
        await pause(0.2)
        XCTAssertTrue(app.transcript.lines.contains { $0.speaker == .you })
        await app.shutdown()
    }

    @MainActor func testShortIndependentInterruptionIsAcceptedBeforeFinal() async {
        for text in ["等一下", "Sorry wait"] {
            let app = make(CountingLayaReasoning())
            await app.start()
            feedEcho(app, far: SyntheticTalk.speech(seed: 1, seconds: 4), mic: SyntheticTalk.speech(seed: 5, seconds: 4, level: 0.1))
            app.receiveMockEvent(.partialTranscript("Please introduce your recent project"), speaker: .them)
            app.receiveMockEvent(.speechActivity(true), speaker: .you)
            await pause(0.45)
            app.receiveMockEvent(.partialTranscript(text), speaker: .you)
            XCTAssertEqual(app.transcript.partialYou, text)
            XCTAssertEqual(app.layaGateStatus, .ownTranscript)
            await app.shutdown()
        }
    }

    @MainActor func testConfirmedTurnDoesNotPassLaterEchoPreview() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning)
        await app.start()
        let own = SyntheticTalk.speech(seed: 4, seconds: 2)
        feedEcho(app, far: [], mic: own)
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        app.receiveMockEvent(.partialTranscript("Let me explain"), speaker: .you)
        XCTAssertEqual(app.transcript.partialYou, "Let me explain")
        // Replace the evidence window, leaving the coordinator's VAD turn continuously active.
        app.echo.begin(sampleRate: SyntheticTalk.rate)
        let far = SyntheticTalk.speech(seed: 1, seconds: 4)
        feedEcho(app, far: far, mic: SyntheticTalk.echo(far, delay: 0.12, gain: 0.1, count: far.count))
        let question = "Please introduce your recent project"
        app.receiveMockEvent(.partialTranscript(question), speaker: .you)
        XCTAssertNotEqual(app.transcript.partialYou, question)
        XCTAssertEqual(app.transcript.lines.filter { $0.speaker == .you }.map(\.content), ["Let me explain"])
        XCTAssertGreaterThan(app.echo.snapshot.heldTurns, 0)
        final(app, text: question, id: "new-question")
        await pause(1.0)
        XCTAssertEqual(reasoning.requests.count, 1, "later echo must not retire the new question or keep the microphone marked speaking")
        await app.shutdown()
    }

    @MainActor func testDelayedOwnFinalUpdatesPreservedLineAcrossRemoteQuestion() {
        let store = TranscriptStore()
        store.preserveOwnPreview("我之前做過")
        store.commit("你負責哪一部分？", speaker: .them)
        store.ingest(.init(id: "late", speaker: .you, text: "我之前做過一個專案", startMS: 0, endMS: 1000, receivedAt: Date()))
        XCTAssertEqual(store.lines.map(\.content), ["我之前做過一個專案", "你負責哪一部分？"])
    }

    /// Hardware report: the recognizer revised words and punctuation between the saved preview and
    /// the final, and each of the user's sentences appeared twice.
    @MainActor func testRevisedOwnFinalReplacesPreservedPreviewInsteadOfDuplicating() {
        let cases: [(preview: String, final: String)] = [
            ("你好，我叫 Kerry，我毕业位于悉尼大学，我是偏计算机和信息技", "你好，我叫 Kerry，我毕位于悉尼大学，我是偏计算机和信息技术"),
            ("Martricks主要是看赵毁率，然后排序质量我看确认模型改动本身有没有变好。线上呢就看点击率转化率人均",
             "Martricks主要是看召毁率，然后排序质量，我看确认模型改动本身有没有变好。线上呢就看点击率转化率人均停留和推荐位置。"),
        ]
        for (n, item) in cases.enumerated() {
            let store = TranscriptStore()
            store.preserveOwnPreview(item.preview)
            store.commit("如果线上服务的 latency 突然升高，你会怎么排查？", speaker: .them)
            store.ingest(.init(id: "final-\(n)", speaker: .you, text: item.final, startMS: 0, endMS: 4000, receivedAt: Date()))
            XCTAssertEqual(store.lines.filter { $0.speaker == .you }.map(\.content), [item.final], "case \(n) duplicated")
        }
        // A different sentence after the preview is a new line, and short previews must match whole.
        let store = TranscriptStore()
        store.preserveOwnPreview("我之前负责推荐系统")
        store.ingest(.init(id: "other", speaker: .you, text: "另外一个问题是延迟", startMS: 0, endMS: 1000, receivedAt: Date()))
        XCTAssertEqual(store.lines.count, 2)
        XCTAssertFalse(TranscriptStore.settles("好的", into: "好吧我想想"))
        XCTAssertTrue(TranscriptStore.settles("好的", into: "好的，我来介绍"))
    }

    /// Apple may finalize only the beginning of a long saved preview, then the rest in a later
    /// final. Both settle on the preserved line; the sentence never appears twice.
    @MainActor func testSegmentedOwnFinalsSettleOnePreservedLine() {
        let preview = "我之前负责推荐系统的召回和排序，主要看点击率和转化率"
        let store = TranscriptStore()
        store.preserveOwnPreview(preview)
        store.commit("那线上指标怎么定？", speaker: .them)
        store.ingest(.init(id: "seg-1", speaker: .you, text: "我之前负责推荐系统的", startMS: 0, endMS: 1200, receivedAt: Date()))
        XCTAssertEqual(store.lines.filter { $0.speaker == .you }.map(\.content), [preview], "first part shown with the pending rest")
        store.ingest(.init(id: "seg-2", speaker: .you, text: "召回和排序，主要看点击率和转化率。", startMS: 1300, endMS: 4000, receivedAt: Date()))
        XCTAssertEqual(store.lines.filter { $0.speaker == .you }.map(\.content), ["我之前负责推荐系统的召回和排序，主要看点击率和转化率。"])
        XCTAssertEqual(store.lines.count, 2)

        // English keeps the space between the settled parts.
        let english = TranscriptStore()
        english.preserveOwnPreview("I worked on the ranking model and we tracked click through rate")
        english.ingest(.init(id: "en-1", speaker: .you, text: "I worked on the ranking model", startMS: 0, endMS: 1500, receivedAt: Date()))
        english.ingest(.init(id: "en-2", speaker: .you, text: "and we tracked click-through rate.", startMS: 1600, endMS: 3500, receivedAt: Date()))
        XCTAssertEqual(english.lines.map(\.content), ["I worked on the ranking model and we tracked click-through rate."])

        // A rest the recognizer settled differently is dropped, not shown beside the new final.
        // A far-end line was committed in between: the rewritten rest still lands on the original line.
        let revised = TranscriptStore()
        revised.preserveOwnPreview("我觉得这个方案的风险主要在数据迁移")
        revised.commit("那成本呢？", speaker: .them)
        revised.ingest(.init(id: "rv-1", speaker: .you, text: "我觉得这个方案的", startMS: 0, endMS: 1000, receivedAt: Date()))
        revised.ingest(.init(id: "rv-2", speaker: .you, text: "成本可以接受。", startMS: 1100, endMS: 2500, receivedAt: Date()))
        XCTAssertEqual(revised.lines.map(\.content), ["我觉得这个方案的成本可以接受。", "那成本呢？"])
        // A later, unrelated final after a long gap starts its own line and drops the stale rest.
        let later = TranscriptStore()
        later.preserveOwnPreview("我觉得这个方案的风险主要在数据迁移")
        later.commit("那成本呢？", speaker: .them)
        later.ingest(.init(id: "lt-1", speaker: .you, text: "我觉得这个方案的", startMS: 0, endMS: 1000, receivedAt: Date()))
        later.ingest(.init(id: "lt-2", speaker: .you, text: "成本可以接受。", startMS: 5000, endMS: 6500, receivedAt: Date()))
        XCTAssertEqual(later.lines.map(\.content), ["我觉得这个方案的", "那成本呢？", "成本可以接受。"])
        // A second saved preview that does not settle the rest also drops it.
        let resaved = TranscriptStore()
        resaved.preserveOwnPreview("我觉得这个方案的风险主要在数据迁移")
        resaved.ingest(.init(id: "rs-1", speaker: .you, text: "我觉得这个方案的", startMS: 0, endMS: 1000, receivedAt: Date()))
        resaved.commit("还有吗？", speaker: .them)
        resaved.preserveOwnPreview("另外团队人手也不够")
        XCTAssertEqual(resaved.lines.map(\.content), ["我觉得这个方案的", "还有吗？", "另外团队人手也不够"])
        // After 12 s the rest is no longer awaited: the next final starts fresh and the rest is dropped.
        let expired = TranscriptStore()
        let start = Date()
        expired.preserveOwnPreview("我觉得这个方案的风险主要在数据迁移", at: start)
        expired.ingest(.init(id: "ex-1", speaker: .you, text: "我觉得这个方案的", startMS: 0, endMS: 1000, receivedAt: start))
        expired.commit("嗯。", speaker: .them)
        expired.ingest(.init(id: "ex-2", speaker: .you, text: "风险主要在数据迁移。", startMS: 1100, endMS: 2500, receivedAt: start.addingTimeInterval(13)))
        XCTAssertEqual(expired.lines.map(\.content), ["我觉得这个方案的", "嗯。", "风险主要在数据迁移。"])
        XCTAssertNil(TranscriptStore.remainder(of: "我之前负责推荐系统", after: "另外一个问题"))
    }

    @MainActor func testMixedQuestionAndReplyInOneFinalKeepsOnlyReply() async {
        let app = make(CountingLayaReasoning())
        await app.start()
        let far = SyntheticTalk.speech(seed: 1, seconds: 6)
        var mic = SyntheticTalk.echo(far, delay: 0.12, gain: 0.1, count: far.count)
        let own = SyntheticTalk.speech(seed: 2, seconds: 2.5)
        for i in own.indices { mic[Int(3 * SyntheticTalk.rate) + i] += own[i] }
        feedEcho(app, far: far, mic: mic)
        let question = "你好我们开始今天的面试请你用一分钟介绍一下自己以及你最近做的一个项目"
        final(app, text: question, id: "question")
        let mixed = "开始今天的面试请你用一分钟介绍一下自己以及你最近好的我来介绍一下"
        app.receiveMockEvent(.partialTranscript(mixed), speaker: .you)
        XCTAssertFalse(app.transcript.partialYou.contains("今天的面试"))
        app.receiveMockEvent(.transcript(.init(id: "mixed", speaker: .you, text: mixed, startMS: 100, endMS: 5900, receivedAt: Date())), speaker: .you)
        XCTAssertEqual(app.transcript.lines.filter { $0.speaker == .you }.map { $0.content.trimmingCharacters(in: .whitespaces) }, ["好的我来介绍一下"])
        XCTAssertTrue(app.transcript.lines.contains { $0.speaker == .them && $0.content.contains(question) })
        await app.shutdown()
    }

    /// Hardware report 2: a long replayed question was held for ~10 s, then a few frames louder than
    /// the predicted replay promoted it to the user's speech. Repeating words keep it held.
    @MainActor func testScatteredLoudFramesDoNotPromoteAReplayedQuestion() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning)
        await app.start()
        // A long question replayed throughout; only its last second carries frames well above the
        // replay, enough to look like the user in a short window but not over the whole utterance.
        let far = SyntheticTalk.speech(seed: 1, seconds: 8)
        var mic = SyntheticTalk.echo(far, delay: 0.12, gain: 0.1, count: far.count)
        let bursts = SyntheticTalk.speech(seed: 7, seconds: 1.0, level: 0.6)
        for i in bursts.indices { mic[Int(7.0 * SyntheticTalk.rate) + i] += bursts[i] }
        let question = "如果产品上线以后有用户反馈异常但是你在自己的电脑上一直无法复现你会怎么排查"
        app.receiveMockEvent(.speechActivity(true), speaker: .them)
        app.receiveMockEvent(.partialTranscript("如果产品上线以后有用户反馈异常但是你在自己的电脑上"), speaker: .them)
        // The first 7 s have arrived when the microphone reports speech; the last second (with the
        // loud frames) arrives while the turn is held, so the recent window spans all of it.
        let cut = Int(7.0 * SyntheticTalk.rate)
        let start = ProcessInfo.processInfo.systemUptime
        SyntheticTalk.feed(app.echo, system: Array(far[..<cut]), mic: Array(mic[..<cut]), base: start - 7)
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        XCTAssertEqual(app.echo.snapshot.heldTurns, 1)
        await pause(0.7)
        SyntheticTalk.feed(app.echo, system: Array(far[cut...]), mic: Array(mic[cut...]), base: start)
        // Precondition: audio alone, over the recent window, would call this the user's speech.
        let now = ProcessInfo.processInfo.systemUptime
        XCTAssertTrue(app.echo.assess(from: now - 1.2, to: now, now: now).isOwn, "fixture must reproduce the misleading frames")
        XCTAssertTrue(app.echo.assess(from: now - 8.8, to: now, now: now).isEcho, "fixture must still be replay overall")
        app.receiveMockEvent(.partialTranscript("如果产品上线以后有用户反馈异常但是你在自己的电脑"), speaker: .you)
        await pause(0.4)
        XCTAssertEqual(app.echo.snapshot.confirmedTurns, 0, "replayed words must stay held despite loud frames")
        app.receiveMockEvent(.speechActivity(false), speaker: .them)
        app.receiveMockEvent(.transcript(.init(id: "them", speaker: .them, text: question, startMS: 0, endMS: 7000, receivedAt: Date())), speaker: .them)
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        app.receiveMockEvent(.transcript(.init(id: "you-echo", speaker: .you, text: question, startMS: 100, endMS: 7100, receivedAt: Date())), speaker: .you)
        await pause(1.0)
        XCTAssertEqual(reasoning.requests.count, 1, "the far end's question must still be answered")
        XCTAssertFalse(app.transcript.lines.contains { $0.speaker == .you })
        await app.shutdown()
    }

    /// Hardware report 3: one microphone turn held a replayed question and then the user's own reply
    /// after the far end stopped. Accepting the reply kept the replayed question as You too.
    @MainActor func testAcceptingAReplyDoesNotKeepTheReplayedQuestionBeforeIt() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning)
        await app.start()
        let rate = SyntheticTalk.rate
        let session = ProcessInfo.processInfo.systemUptime // audio t = 0 at the session start
        let far = SyntheticTalk.speech(seed: 1, seconds: 4) + [Float](repeating: 0, count: Int(2.4 * rate))
        var mic = SyntheticTalk.echo(far, delay: 0.12, gain: 0.1, count: far.count)
        let reply = SyntheticTalk.speech(seed: 8, seconds: 0.9)
        for i in reply.indices { mic[Int(4.8 * rate) + i] += reply[i] }
        var fed = 0
        /// Streams audio up to session time `t` in real time, as capture does.
        func stream(until t: Double) async {
            while true {
                let now = ProcessInfo.processInfo.systemUptime - session
                let target = min(Int(min(t, now) * rate) / 320 * 320, far.count)
                if target > fed {
                    SyntheticTalk.feed(app.echo, system: Array(far[fed..<target]), mic: Array(mic[fed..<target]), base: session + Double(fed) / rate)
                    fed = target
                }
                if now >= t { return }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }
        let question = "如果产品上线以后有用户反馈异常但是你在自己的电脑上一直无法复现你会怎么排查"
        await stream(until: 0.8)
        app.receiveMockEvent(.speechActivity(true), speaker: .them)
        app.receiveMockEvent(.partialTranscript("如果产品上线以后"), speaker: .them)
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        await stream(until: 2.5)
        app.receiveMockEvent(.partialTranscript("如果产品上线以后有用户反馈异常但是你在自己的电脑上"), speaker: .them)
        app.receiveMockEvent(.partialTranscript("如果产品上线以后有用户反馈异常但是你在自己的电脑"), speaker: .you)
        await stream(until: 4.7)
        XCTAssertEqual(app.echo.snapshot.confirmedTurns, 0, "the replayed question stays held")
        app.receiveMockEvent(.speechActivity(false), speaker: .them)
        app.receiveMockEvent(.transcript(.init(id: "them", speaker: .them, text: question, startMS: 0, endMS: 4000, receivedAt: Date())), speaker: .them)
        // The far end is silent; the user replies within the same microphone turn.
        await stream(until: 6.4)
        XCTAssertEqual(app.echo.snapshot.confirmedTurns, 1, "the user's reply over a silent far end is accepted")
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        app.receiveMockEvent(.transcript(.init(id: "you-echo", speaker: .you, text: question, startMS: 120, endMS: 4120, receivedAt: Date())), speaker: .you)
        app.receiveMockEvent(.transcript(.init(id: "you-reply", speaker: .you, text: "好的", startMS: 4800, endMS: 5700, receivedAt: Date())), speaker: .you)
        await pause(0.3)
        let mine = app.transcript.lines.filter { $0.speaker == .you }.map(\.content)
        XCTAssertFalse(mine.joined().contains("无法复现"), "the replayed question must not appear as You")
        XCTAssertTrue(mine.joined().contains("好的"), "the user's reply is kept")
        XCTAssertEqual(app.echo.snapshot.confirmedTurnEchoFinals, 1)
        await app.shutdown()
    }

    @MainActor func testDifferentWordsOverTheFarEndAreConfirmedAsBargeIn() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning)
        await app.start()
        feedEcho(app, far: SyntheticTalk.speech(seed: 1, seconds: 4), mic: SyntheticTalk.speech(seed: 5, seconds: 4, level: 0.1))
        app.receiveMockEvent(.speechActivity(true), speaker: .them)
        app.receiveMockEvent(.partialTranscript("Please introduce your most recent project"), speaker: .them)
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        XCTAssertEqual(app.echo.snapshot.heldTurns, 1, "undecided audio is held first")
        await pause(0.5)
        app.receiveMockEvent(.partialTranscript("Sorry could I quickly finish answering the previous question about caching"), speaker: .you)
        XCTAssertTrue([.ownSpeech, .ownTranscript].contains(app.layaGateStatus), "different words while the far end talks are the user")
        XCTAssertFalse(app.transcript.partialYou.isEmpty)
        final(app, text: "Please introduce your most recent project", id: "them")
        app.receiveMockEvent(.speechActivity(false), speaker: .them)
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        final(app, text: "Sorry could I quickly finish answering the previous question about caching", id: "you", speaker: .you)
        await pause(1.0)
        XCTAssertEqual(reasoning.requests.count, 1, "talking over the question keeps it; its score decides")
        XCTAssertTrue(app.transcript.lines.contains { $0.speaker == .you })
        XCTAssertEqual(app.echo.snapshot.textOwnConfirms, 1)
        await app.shutdown()
    }

    /// Two recognizers can transcribe one replay quite differently (mixed languages, homophones).
    /// Replayed audio whose words differ from the far end's text must stay held, not retire the question.
    @MainActor func testReplayWithDifferentRecognizedWordsStaysHeld() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning)
        await app.start()
        let far = SyntheticTalk.speech(seed: 1, seconds: 4)
        feedEcho(app, far: far, mic: SyntheticTalk.echo(far, delay: 0.12, gain: 0.1, count: far.count))
        app.receiveMockEvent(.speechActivity(true), speaker: .them)
        app.receiveMockEvent(.partialTranscript("Please introduce your most recent project"), speaker: .them)
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        await pause(0.5)
        app.receiveMockEvent(.partialTranscript("Lease in reduce yo mows recent pro jet"), speaker: .you)
        XCTAssertTrue(app.transcript.partialYou.isEmpty, "replay with differently recognized words is not the user")
        XCTAssertEqual(app.echo.snapshot.textOwnConfirms, 0)
        XCTAssertGreaterThan(app.echo.snapshot.heldTurns, 0)
        final(app, text: "Please introduce your most recent project", id: "them")
        app.receiveMockEvent(.speechActivity(false), speaker: .them)
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        await pause(1.0)
        XCTAssertEqual(reasoning.requests.count, 1, "the question is still answered")
        await app.shutdown()
    }

    /// Automatic answers: the follow-up sees the previous draft and the previous question. The
    /// queue marks a question as previous when it is queued, which used to hide it from itself.
    @MainActor func testAutomaticFollowUpSeesPreviousAnswerAndQuestion() async {
        let reasoning = CountingLayaReasoning()
        reasoning.answerText = "## 建议回答\n我从零**自建社群 160+ 用户沉淀**。"
        let app = make(reasoning)
        await app.start()
        final(app, text: "谈谈你的社群运营经历", id: "q1")
        await pause(1.0)
        XCTAssertEqual(reasoning.requests.count, 1)
        final(app, text: "我从零自建社群，沉淀了一百六十多个用户。", id: "me", speaker: .you, offset: 3000)
        await pause(0.3)
        final(app, text: "你怎么实现的 160+ 这个数字", id: "q2", offset: 6000)
        await pause(1.0)
        XCTAssertEqual(reasoning.requests.count, 2)
        let second = reasoning.requests[1]
        XCTAssertTrue(second.input.contains("自建社群 160+ 用户沉淀"))
        XCTAssertTrue(second.instructions.contains("Never ask the other side what it means"))
        XCTAssertTrue(second.query.semantic.contains("Previous question: 谈谈你的社群运营经历"))
        await app.shutdown()
    }

    func testEchoMonitorLockFreeAssessMatchesReferenceUnderConcurrentObserve() {
        let rate = SyntheticTalk.rate
        let base: TimeInterval = 100.0
        let far = SyntheticTalk.speech(seed: 1, seconds: 6)
        var mic = SyntheticTalk.echo(far, delay: 0.12, gain: 0.1, count: far.count)
        let own = SyntheticTalk.speech(seed: 2, seconds: 2.0)
        for i in own.indices { mic[Int(4.0 * rate) + i] += own[i] }

        let step = Int(rate * 0.02)
        let offsets = Array(stride(from: 0, to: far.count, by: step))
        let systemChunks: [(Data, TimeInterval)] = offsets.map { start in
            let end = min(start + step, far.count)
            return (SyntheticTalk.pcm(far[start..<end]), base + Double(end) / rate)
        }
        let micChunks: [(Data, TimeInterval)] = offsets.map { start in
            let end = min(start + step, far.count)
            return (SyntheticTalk.pcm(mic[start..<end]), base + Double(end) / rate + 0.003)
        }

        // Single-threaded reference run.
        let reference = EchoMonitor()
        reference.begin(sampleRate: rate)
        for i in systemChunks.indices {
            reference.observe(systemChunks[i].0, source: .system, at: systemChunks[i].1)
            reference.observe(micChunks[i].0, source: .mic, at: micChunks[i].1)
        }
        let refEcho = reference.assess(from: base, to: base + 3.8, now: base + 6.0)
        let refOwn = reference.assess(from: base + 4.0, to: base + 6.0, now: base + 6.0)
        let refSnapshot = reference.snapshot
        XCTAssertEqual(refEcho.verdict, .echo)
        XCTAssertEqual(refOwn.verdict, .own)
        XCTAssertTrue(refEcho.echoPathKnown)
        XCTAssertNotNil(refSnapshot.pathLagMS)

        // Concurrent run: two background capture threads hammer observe(...) while the caller
        // continuously runs lock-free assess(...). Passing now == base ensures frames are only
        // classified once their system reference has arrived, matching the reference deterministically.
        let concurrent = EchoMonitor()
        concurrent.begin(sampleRate: rate)

        final class AtomicState: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            private var maxObserveSec: TimeInterval = 0
            func recordObserve(_ duration: TimeInterval) {
                lock.lock()
                if duration > maxObserveSec { maxObserveSec = duration }
                lock.unlock()
            }
            func markDone() { lock.lock(); done = true; lock.unlock() }
            var isDone: Bool { lock.lock(); defer { lock.unlock() }; return done }
            var maxLatency: TimeInterval { lock.lock(); defer { lock.unlock() }; return maxObserveSec }
        }

        let state = AtomicState()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            for (data, at) in systemChunks {
                let t0 = ProcessInfo.processInfo.systemUptime
                concurrent.observe(data, source: .system, at: at)
                state.recordObserve(ProcessInfo.processInfo.systemUptime - t0)
                usleep(100)
            }
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            for (data, at) in micChunks {
                let t0 = ProcessInfo.processInfo.systemUptime
                concurrent.observe(data, source: .mic, at: at)
                state.recordObserve(ProcessInfo.processInfo.systemUptime - t0)
                usleep(100)
            }
            group.leave()
        }

        DispatchQueue.global(qos: .utility).async {
            group.wait()
            state.markDone()
        }

        var assessCalls = 0
        while !state.isDone {
            _ = concurrent.assess(from: base, to: base + 6.0, now: base)
            assessCalls += 1
        }
        group.wait()

        let concEcho = concurrent.assess(from: base, to: base + 3.8, now: base + 6.0)
        let concOwn = concurrent.assess(from: base + 4.0, to: base + 6.0, now: base + 6.0)
        let concSnapshot = concurrent.snapshot

        XCTAssertGreaterThan(assessCalls, 0, "assess() must execute concurrently while observe() is active")
        XCTAssertLessThan(state.maxLatency, 0.05, "observe() must not stall behind heavy correlation loops")
        XCTAssertEqual(concEcho, refEcho, "Concurrent lock-free assess must match single-threaded echo verdict")
        XCTAssertEqual(concOwn, refOwn, "Concurrent lock-free assess must match single-threaded own-speech verdict")
        XCTAssertEqual(concSnapshot.pathLagMS, refSnapshot.pathLagMS)
        XCTAssertEqual(concSnapshot.pathGainDB, refSnapshot.pathGainDB)
        XCTAssertEqual(concSnapshot.bestCorrelationPercent, refSnapshot.bestCorrelationPercent)
        XCTAssertEqual(concSnapshot.bestLagMS, refSnapshot.bestLagMS)
    }

    @MainActor func testAudioCaptureManagerBoundsStartAndRollbackTimeouts() async throws {
        final class HangingHandle: AudioCaptureManager.StreamHandle, @unchecked Sendable {
            let hangStart: Bool
            let hangStop: Bool
            init(hangStart: Bool, hangStop: Bool) {
                self.hangStart = hangStart
                self.hangStop = hangStop
            }
            func startCapture() async throws {
                if hangStart {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                }
            }
            func stopCapture() async throws {
                if hangStop {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                }
            }
        }

        // 1. Hung StreamHandle.startCapture() times out cleanly and invalidates its gate.
        let manager = AudioCaptureManager()
        manager.startTimeoutSeconds = 0.12
        manager.stopTimeoutSeconds = 0.12
        var lateDeliver: (@Sendable (Data, TimeInterval) -> Void)?
        var receivedFrames = 0
        manager.onPCM16 = { _, _ in receivedFrames += 1 }
        manager.testStreamFactory = { deliver in
            lateDeliver = deliver
            return HangingHandle(hangStart: true, hangStop: false)
        }
        let startBegin = ProcessInfo.processInfo.systemUptime
        await manager.start()
        let startElapsed = ProcessInfo.processInfo.systemUptime - startBegin
        XCTAssertLessThan(startElapsed, 1.5, "Hung startCapture() must be bounded by startTimeoutSeconds")
        XCTAssertFalse(manager.isCapturing)
        XCTAssertEqual(manager.lastError, "System audio capture timed out while starting. Check Screen Recording permission or retry.")
        lateDeliver?(Data(count: 640), ProcessInfo.processInfo.systemUptime)
        XCTAssertEqual(receivedFrames, 0, "Timed-out start must invalidate its gate so late frames are dropped")

        // 2. Rollback stopCapture() after stop() races with start() is bounded by stopTimeoutSeconds.
        var releaseFactory: CheckedContinuation<Void, Never>?
        manager.startTimeoutSeconds = 2.0
        manager.stopTimeoutSeconds = 0.12
        manager.testStreamFactory = { _ in
            await withCheckedContinuation { cont in releaseFactory = cont }
            return HangingHandle(hangStart: false, hangStop: true)
        }
        let racingStart = Task { await manager.start() }
        for _ in 0..<40 where releaseFactory == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(releaseFactory)
        await manager.stop()
        let rollbackBegin = ProcessInfo.processInfo.systemUptime
        releaseFactory?.resume()
        await racingStart.value
        let rollbackElapsed = ProcessInfo.processInfo.systemUptime - rollbackBegin
        XCTAssertLessThan(rollbackElapsed, 1.5, "Hung rollback stopCapture() must be bounded by stopTimeoutSeconds")
        XCTAssertFalse(manager.isCapturing)
    }

    @MainActor func testAudioCaptureManagerStopsLateStartAfterTimeoutWithoutDisruptingNextSession() async throws {
        final class CancellationIgnoringHandle: AudioCaptureManager.StreamHandle, @unchecked Sendable {
            private let lock = NSLock()
            private let blockStart: Bool
            private var startContinuation: CheckedContinuation<Void, Never>?
            private var startReleased = false
            private var _stopCount = 0
            let deliver: @Sendable (Data, TimeInterval) -> Void

            init(blockStart: Bool, deliver: @escaping @Sendable (Data, TimeInterval) -> Void) {
                self.blockStart = blockStart
                self.deliver = deliver
            }

            var stopCount: Int {
                lock.lock(); defer { lock.unlock() }
                return _stopCount
            }

            func startCapture() async throws {
                guard blockStart else { return }
                // Deliberately ignores Task cancellation to mirror ScreenCaptureKit XPC startCapture().
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    lock.lock()
                    if startReleased {
                        lock.unlock()
                        cont.resume()
                    } else {
                        startContinuation = cont
                        lock.unlock()
                    }
                }
            }

            func releaseStart() {
                lock.lock()
                startReleased = true
                let cont = startContinuation
                startContinuation = nil
                lock.unlock()
                cont?.resume()
            }

            func stopCapture() async throws {
                lock.lock()
                _stopCount += 1
                lock.unlock()
            }
        }

        let sampleRate = 24_000.0
        let sampleCount = Int(sampleRate * 0.2) // 0.2 s at 24 kHz mono PCM16
        let silentFrame = Data(count: sampleCount * 2)
        var loudSamples = [Int16](repeating: 0, count: sampleCount)
        for i in 0..<sampleCount {
            let phase = 2.0 * Double.pi * 1_000.0 * Double(i) / sampleRate
            loudSamples[i] = Int16(16_000.0 * sin(phase)).littleEndian
        }
        let loudFrame = loudSamples.withUnsafeBytes { Data($0) }

        let manager = AudioCaptureManager()
        manager.configure(sampleRate: sampleRate)
        manager.startTimeoutSeconds = 0.15
        manager.stopTimeoutSeconds = 0.5

        let flow = AudioFlowMonitor()
        flow.begin(sampleRate: sampleRate)
        let echo = EchoMonitor()
        echo.begin(sampleRate: sampleRate)
        manager.flow = flow
        manager.echo = echo

        let receivedLock = NSLock()
        var received: [(Data, UUID)] = []
        manager.onPCM16 = { data, epoch in
            receivedLock.lock()
            received.append((data, epoch))
            receivedLock.unlock()
        }
        func receivedSnapshot() -> [(Data, UUID)] {
            receivedLock.lock(); defer { receivedLock.unlock() }
            return received
        }

        // 1. Start session A: startCapture() blocks ignoring cancellation and times out.
        let epochA = UUID()
        var handleA: CancellationIgnoringHandle?
        manager.testStreamFactory = { deliver in
            let handle = CancellationIgnoringHandle(blockStart: true, deliver: deliver)
            handleA = handle
            return handle
        }
        await manager.start(sessionID: epochA)
        let unwrappedA = try XCTUnwrap(handleA)
        XCTAssertFalse(manager.isCapturing)
        XCTAssertTrue(manager.lastError?.lowercased().contains("timed out") == true,
                      "Timed-out start must report a timeout error; got: \(String(describing: manager.lastError))")
        XCTAssertEqual(unwrappedA.stopCount, 0)

        // 2. Start session B with a healthy handle -> succeeds and delivers frame B with epochB.
        let epochB = UUID()
        var handleB: CancellationIgnoringHandle?
        manager.testStreamFactory = { deliver in
            let handle = CancellationIgnoringHandle(blockStart: false, deliver: deliver)
            handleB = handle
            return handle
        }
        await manager.start(sessionID: epochB)
        let unwrappedB = try XCTUnwrap(handleB)
        XCTAssertTrue(manager.isCapturing)
        XCTAssertNil(manager.lastError)

        let tB1 = ProcessInfo.processInfo.systemUptime
        unwrappedB.deliver(silentFrame, tB1)
        XCTAssertEqual(receivedSnapshot().map(\.1), [epochB])
        XCTAssertEqual(flow.snapshot().audioSeconds, 0.2, accuracy: 0.01)
        XCTAssertEqual(flow.snapshot().verdict, .digitalSilence)
        XCTAssertFalse(echo.assess(from: tB1 - 0.5, to: tB1 + 0.1, now: tB1).systemActive)

        // 3. Release handle A's startCapture() so A succeeds late after timeout.
        unwrappedA.releaseStart()

        // 4. Wait briefly for A's late cleanup task to run.
        for _ in 0..<100 where unwrappedA.stopCount == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 20_000_000)

        // 5. Verify A was stopped, late frames from A are dropped, and B remains completely intact.
        XCTAssertEqual(unwrappedA.stopCount, 1, "Late startCapture() resolution after timeout must invoke stopCapture() on handle A")
        XCTAssertEqual(unwrappedB.stopCount, 0, "Late cleanup of A must not stop active handle B")
        XCTAssertTrue(manager.isCapturing)
        XCTAssertNil(manager.lastError)

        // Emit a loud, delayed frame from A: must never reach onPCM16, flow, or echo.
        unwrappedA.deliver(loudFrame, tB1 - 0.6)
        XCTAssertEqual(receivedSnapshot().map(\.1), [epochB], "Late frame from A must not reach onPCM16")
        XCTAssertEqual(flow.snapshot().audioSeconds, 0.2, accuracy: 0.01, "Late frame from A must not reach flow monitor")
        XCTAssertEqual(flow.snapshot().verdict, .digitalSilence, "Late loud frame from A must not affect flow peak/verdict")
        XCTAssertLessThan(echo.snapshot.systemDelayMSMax, 300, "Late delayed frame from A must not reach echo monitor")
        XCTAssertFalse(echo.assess(from: tB1 - 1.0, to: tB1 + 0.1, now: tB1).systemActive, "Late loud frame from A must not activate echo monitor")

        // Deliver another frame from B -> still arrives cleanly with epochB and reaches flow & echo.
        let tB2 = ProcessInfo.processInfo.systemUptime
        unwrappedB.deliver(loudFrame, tB2)
        XCTAssertEqual(receivedSnapshot().map(\.1), [epochB, epochB])
        XCTAssertEqual(flow.snapshot().audioSeconds, 0.4, accuracy: 0.01)
        XCTAssertEqual(flow.snapshot().verdict, .audioWithoutText)
        XCTAssertTrue(echo.assess(from: tB1 - 1.0, to: tB2 + 0.1, now: tB2).systemActive)

        // 6. Stop manager and verify B is stopped cleanly.
        await manager.stop()
        XCTAssertFalse(manager.isCapturing)
        XCTAssertEqual(unwrappedB.stopCount, 1)
        XCTAssertEqual(unwrappedA.stopCount, 1)
    }

    /// Filling the pause right after a question ("嗯，好的，我想一下") must not cancel it, and the
    /// answer starts while you are still talking.
    @MainActor func testTalkingRightAfterAQuestionKeepsIt() async {
        var dispatched = 0
        let gate = LayaTriggerController(predict: { _, _ in try await Task.sleep(nanoseconds: 200_000_000); return 0.95 },
                                         onTrigger: { _ in dispatched += 1; return true })
        gate.configure(enabled: true, threshold: 0.8, cooldown: 0)
        gate.setSpeaking(true, speaker: .them); gate.setSpeaking(false, speaker: .them)
        gate.submit(.init(text: "请你介绍一下你最近做的一个项目", context: "", speaker: .them, isFinal: true, sourceID: "a"))
        await pause(0.05)
        gate.setSpeaking(true, speaker: .you); gate.ownTranscript()
        await pause(0.8)
        XCTAssertEqual(dispatched, 1, "dispatched while you are still talking")
        // Your speech started first; their final transcript arrives a moment later.
        dispatched = 0; gate.reset(); gate.configure(enabled: true, threshold: 0.8, cooldown: 0)
        gate.setSpeaking(true, speaker: .them); gate.setSpeaking(false, speaker: .them)
        await pause(0.3)
        gate.setSpeaking(true, speaker: .you)
        await pause(0.5)
        gate.submit(.init(text: "请你介绍一下你最近做的一个项目", context: "", speaker: .them, isFinal: true, sourceID: "b"))
        await pause(0.8)
        XCTAssertEqual(dispatched, 1, "a late final of the question you are filling in after is still answered")
        // An own transcript without a speech-start event behaves the same.
        dispatched = 0; gate.reset(); gate.configure(enabled: true, threshold: 0.8, cooldown: 0)
        gate.submit(.init(text: "Why did you choose RAG?", context: "", speaker: .them, isFinal: true, sourceID: "c"))
        gate.ownTranscript()
        await pause(0.8)
        XCTAssertEqual(dispatched, 1)
    }
    /// Starting to talk well after their question means you are answering it yourself.
    @MainActor func testTalkingLaterStillCancelsAPendingQuestion() async {
        var dispatched = 0
        let gate = LayaTriggerController(predict: { _, _ in try await Task.sleep(nanoseconds: 3_600_000_000); return 0.95 },
                                         onTrigger: { _ in dispatched += 1; return true })
        gate.configure(enabled: true, threshold: 0.8, cooldown: 0)
        gate.setSpeaking(true, speaker: .them); gate.setSpeaking(false, speaker: .them)
        gate.submit(.init(text: "请你介绍一下你最近做的一个项目", context: "", speaker: .them, isFinal: true, sourceID: "a"))
        await pause(LayaTriggerController.ownSpeechGrace + 0.3)
        gate.setSpeaking(true, speaker: .you)
        await pause(0.8)
        XCTAssertEqual(dispatched, 0)
    }
    /// The full path: their question, then you fill the pause at once. The answer is generated
    /// while you talk and is not delayed until you stop.
    @MainActor func testFillerRightAfterQuestionStillGetsAnAnswer() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning); await app.start()
        app.receiveMockEvent(.speechActivity(true), speaker: .them)
        app.receiveMockEvent(.speechActivity(false), speaker: .them)
        final(app, text: "请你介绍一下你最近做的一个项目", id: "q")
        await pause(0.05)
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        app.receiveMockEvent(.partialTranscript("嗯，好的，这个问题我想一下"), speaker: .you)
        await pause(1.2)
        XCTAssertEqual(reasoning.requests.count, 1, "answered while you are still talking")
        final(app, text: "嗯，好的，这个问题我想一下", id: "me", speaker: .you, offset: 1500)
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        await pause(0.5)
        XCTAssertEqual(reasoning.requests.count, 1)
        XCTAssertEqual(app.answers.first?.store.state, .completed)
        await app.shutdown()
    }
    /// GPT-Live-1 path: a reply you begin right after the question is not "already answered".
    func testOwnReplyRightAfterQuestionIsNotAlreadyAnswered() {
        let now = Date()
        func state(ownStartsAfter seconds: Double) -> ConversationState {
            var state = ConversationState()
            _ = state.append(.init(id: "q", speaker: .them, text: "请你介绍一下你最近做的一个项目", startMS: 0, endMS: 2000, receivedAt: now))
            // Your two-second filler started `seconds` after their question arrived.
            _ = state.append(.init(id: "me", speaker: .you, text: "嗯，好的，这个问题我想一下", startMS: 3000, endMS: 5000,
                                   receivedAt: now.addingTimeInterval(seconds + 2)))
            return state
        }
        var soon = state(ownStartsAfter: 0.5)
        XCTAssertNotNil(soon.candidate(speaker: .them, now: now.addingTimeInterval(3), cooldown: 0))
        var later = state(ownStartsAfter: ConversationState.ownReplyGrace + 1)
        XCTAssertNil(later.candidate(speaker: .them, now: now.addingTimeInterval(7), cooldown: 0))
        XCTAssertEqual(later.phase, .answered)
    }
    @MainActor func testInterruptionReportsWhetherItRetiredAQuestionOrAJudgement() async {
        var events: [LayaGateEvent] = []
        var dispatched = 0
        let gate = LayaTriggerController(predict: { _, _ in try await Task.sleep(nanoseconds: 300_000_000); return 0.99 },
                                         onTrigger: { _ in dispatched += 1; return true },
                                         timing: .init(ownSpeechGrace: 0.05))
        gate.onEvent = { events.append($0) }
        gate.configure(enabled: true, threshold: 0.5, cooldown: 0)
        // Talking over the other side while it is still speaking keeps its question.
        gate.setSpeaking(true, speaker: .them)
        gate.submit(.init(text: "Please introduce your project", context: "", speaker: .them, isFinal: true, sourceID: "a"))
        await pause(0.1)
        XCTAssertTrue(events.contains(.predictionStarted))
        gate.setSpeaking(true, speaker: .you)
        XCTAssertTrue(events.contains(.overlapKept))
        XCTAssertFalse(events.contains(.candidateRetired))
        gate.setSpeaking(false, speaker: .you)
        // Talking well after they finished (past the grace period) means you answered it
        // yourself: that interrupts the question and its judgement in flight.
        gate.submit(.init(text: "Tell me about a hard bug", context: "", speaker: .them, isFinal: true, sourceID: "b"))
        gate.setSpeaking(false, speaker: .them)
        await pause(0.15)
        events.removeAll()
        gate.setSpeaking(true, speaker: .you)
        XCTAssertTrue(events.contains(.candidateRetired))
        XCTAssertEqual(events.last, .ownSpeech)
        await pause(0.5)
        XCTAssertLessThanOrEqual(dispatched, 1, "only the question talked over may be answered")
    }

    func testRemoteListeningWithoutSystemAudioShowsADegradedNotice() {
        let notice = AppCoordinator.captureNotice(mode: .remote, systemCapturing: false, micCapturing: true)
        XCTAssertEqual(notice, AppCoordinator.systemAudioMissingNotice)
        XCTAssertNil(AppCoordinator.captureNotice(mode: .remote, systemCapturing: true, micCapturing: true))
        XCTAssertNil(AppCoordinator.captureNotice(mode: .inPerson, systemCapturing: false, micCapturing: true))
        XCTAssertNotEqual(L10n.text(AppCoordinator.systemAudioMissingNotice, language: .simplifiedChinese), AppCoordinator.systemAudioMissingNotice)
        XCTAssertNotEqual(L10n.text(AppCoordinator.systemAudioMissingNotice, language: .traditionalChinese), AppCoordinator.systemAudioMissingNotice)
    }

    @MainActor private func make(_ reasoning: CountingLayaReasoning,
                                predictor: ((String, String) async throws -> Double)? = { _, _ in 0.95 }) -> AppCoordinator {
        let suiteName = "LiveCopilot-Laya-Tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("laya-missing-" + UUID().uuidString)
        let app = AppCoordinator(mock: true, layaRoot: root, layaPredictor: predictor,
                                 mockReasoning: reasoning, emitMockConversation: false, mockDefaults: defaults)
        app.settings.automaticSuggestions = true
        app.settings.listeningService = .paraformer
        app.settings.mode = .remote
        app.settings.layaThreshold = 0.8
        return app
    }
    @MainActor private func pause(_ seconds: Double = 1.05) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
    @MainActor private func final(_ app: AppCoordinator, text: String, id: String = UUID().uuidString,
                                  speaker: Speaker = .them, offset: Int = 0) {
        app.receiveMockEvent(.transcript(.init(id: id, speaker: speaker, text: text,
                                             startMS: offset, endMS: offset + 1000, receivedAt: Date())), speaker: speaker)
    }
    @MainActor func testSettingsDiagnosticNeverCallsAnswerService() async throws {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning) { text, _ in text.hasSuffix("about") ? 0.1 : 0.95 }
        let question = try await app.testLayaTrigger(text: "Could you explain the retry policy?")
        XCTAssertTrue(question.decision.shouldTrigger)
        XCTAssertEqual(question.score, 0.95)
        XCTAssertEqual(question.threshold, 0.8)
        XCTAssertGreaterThanOrEqual(question.predictionMS, 0)
        let unfinished = try await app.testLayaTrigger(text: "I would like to ask you about")
        XCTAssertEqual(unfinished.decision, .belowThreshold)
        XCTAssertTrue(reasoning.requests.isEmpty)
        XCTAssertFalse(app.isRunning)
        XCTAssertFalse(app.isTestingLaya)
        await app.shutdown()
    }
    @MainActor func testSettingsDiagnosticRejectsInputAndLiveSession() async {
        let reasoning = CountingLayaReasoning()
        var calls = 0
        let app = make(reasoning) { _, _ in calls += 1; return 0.95 }
        for text in ["  ", String(repeating: "中", count: 22000)] {
            do { _ = try await app.testLayaTrigger(text: text); XCTFail("Invalid input accepted") } catch { }
        }
        XCTAssertEqual(calls, 0)
        await app.start()
        do { _ = try await app.testLayaTrigger(text: "Why?"); XCTFail("Test ran during listening") } catch { }
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(reasoning.requests.isEmpty)
        await app.shutdown()
    }
    func testDiagnosticPolicyKeepsExistingThresholdSemantics() {
        XCTAssertEqual(LayaTriggerDecision.evaluate(score: 0.7, threshold: 0.8), .belowThreshold)
        XCTAssertEqual(LayaTriggerDecision.evaluate(score: 0.85, threshold: 0.8), .threshold)
        XCTAssertEqual(LayaTriggerDecision.evaluate(score: 0.2, threshold: 0.8), .belowThreshold)
        XCTAssertEqual(LayaTriggerDecision.evaluate(score: 0.99, threshold: 0.8), .threshold)
        XCTAssertFalse(LayaTriggerDecision.evaluate(score: .nan, threshold: 0.8).shouldTrigger)
    }
    @MainActor func testGateRegressionSuite() async throws {
        let passed = try await LayaTriggerChecks.run()
        XCTAssertGreaterThan(passed.count, 10)
    }
    @MainActor func testScoresPartialButDispatchesExactFinalOnceAfterSilence() async {
        let reasoning = CountingLayaReasoning()
        var scored: [String] = []
        let app = make(reasoning) { text, _ in scored.append(text); return 0.95 }
        await app.start()
        app.receiveMockEvent(.speechActivity(true), speaker: .them)
        app.receiveMockEvent(.partialTranscript("Could you explain caching"), speaker: .them)
        await pause(0.5)
        XCTAssertFalse(scored.isEmpty)
        XCTAssertTrue(reasoning.requests.isEmpty, "Partial captions must never dispatch an answer")
        let text = "Could you explain caching and its invalidation strategy?"
        final(app, text: text, id: "exact-final")
        await pause()
        XCTAssertTrue(reasoning.requests.isEmpty, "Active speech must suppress dispatch")
        app.receiveMockEvent(.speechActivity(false), speaker: .them)
        await pause()
        XCTAssertEqual(reasoning.requests.count, 1)
        XCTAssertEqual(app.suggestion.question, text)
        XCTAssertEqual(scored.last, text)
        XCTAssertTrue(reasoning.requests.first?.conversation.contains(text) == true)
        final(app, text: text, id: "exact-final")
        app.receiveMockEvent(.delegation(id: "must-not-double-trigger", offsetMS: 1000), speaker: .them)
        await pause()
        XCTAssertEqual(reasoning.requests.count, 1)
        await app.shutdown()
    }
    @MainActor func testOwnSpeechAndManualQuestionInvalidatePendingAutomaticAnswer() async {
        let reasoning = CountingLayaReasoning(), app = make(reasoning)
        await app.start()
        // You talk over the other side before it has finished: its question is kept and answered.
        app.receiveMockEvent(.speechActivity(true), speaker: .them)
        final(app, text: "How does the deployment process work?")
        app.receiveMockEvent(.speechActivity(true), speaker: .you)
        app.receiveMockEvent(.speechActivity(false), speaker: .them)
        await pause()
        XCTAssertEqual(reasoning.requests.count, 1, "a question you talked over is still answered")
        app.receiveMockEvent(.speechActivity(false), speaker: .you)
        // A manual question retires a pending automatic one.
        final(app, text: "Please explain the database backup policy.", offset: 4000)
        app.askText("Manual question has priority")
        await pause()
        XCTAssertEqual(reasoning.requests.count, 2)
        XCTAssertEqual(app.suggestion.question, "Manual question has priority")
        XCTAssertFalse(reasoning.requests.contains { $0.query.question.contains("database backup") }, "the pending automatic question was not retired")
        await app.shutdown()
    }
    @MainActor func testStopResetAndDisableDiscardPendingDecision() async {
        for operation in 0..<3 {
            let reasoning = CountingLayaReasoning(), app = make(reasoning)
            await app.start()
            final(app, text: "Which architecture would you choose for this project?")
            if operation == 0 { await app.stop() }
            else if operation == 1 { await app.resetConversation() }
            else { app.settings.automaticSuggestions = false }
            await pause()
            XCTAssertTrue(reasoning.requests.isEmpty, "Operation \(operation) left a stale automatic request")
            app.askText("Manual generation remains available")
            await pause(0.2)
            XCTAssertEqual(reasoning.requests.count, 1)
            await app.shutdown()
        }
    }
    @MainActor func testMissingRuntimeDoesNotFallBackToProviderButAllowsManual() async {
        let reasoning = CountingLayaReasoning(), app = make(reasoning, predictor: nil)
        await app.start()
        final(app, text: "What is the latency of method B?")
        app.receiveMockEvent(.delegation(id: "no-paid-fallback", offsetMS: 1000), speaker: .them)
        await pause()
        XCTAssertTrue(reasoning.requests.isEmpty)
        XCTAssertFalse(app.laya.isReady)
        app.requestSuggestion()
        await pause(0.2)
        XCTAssertEqual(reasoning.requests.count, 1)
        await app.shutdown()
    }
    @MainActor func testFailedPredictorDoesNotCallReasoning() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning) { _, _ in throw CancellationError() }
        await app.start()
        final(app, text: "Please explain why the service is unavailable.")
        await pause()
        XCTAssertTrue(reasoning.requests.isEmpty)
        await app.shutdown()
    }
    @MainActor func testQuestionWaitsForBusyAnswerAndReusesItsScore() async {
        let reasoning = CountingLayaReasoning()
        reasoning.hold = true
        var scores = 0
        let app = make(reasoning) { _, _ in scores += 1; return 0.95 }
        await app.start()
        app.askText("Manual answer still streaming")
        await pause(0.2)
        final(app, text: "What is your approach to deployment safety?")
        await pause()
        XCTAssertEqual(reasoning.requests.count, 1)
        XCTAssertEqual(scores, 1)
        // Coordinator cooldown also applies to manual answers.
        await pause(6.1)
        reasoning.hold = false
        reasoning.finishHeld()
        await pause(0.3)
        XCTAssertEqual(reasoning.requests.count, 2)
        XCTAssertEqual(scores, 1, "Pending question must reuse its local score")
        await app.shutdown()
    }
    @MainActor func testLatePredictionCannotDispatchAfterReset() async {
        let reasoning = CountingLayaReasoning()
        var continuation: CheckedContinuation<Double, Never>?
        let app = make(reasoning) { _, _ in await withCheckedContinuation { continuation = $0 } }
        await app.start()
        final(app, text: "Please explain the reasoning behind this design.")
        await pause(0.2)
        XCTAssertNotNil(continuation)
        await app.resetConversation()
        continuation?.resume(returning: 0.99)
        await pause()
        XCTAssertTrue(reasoning.requests.isEmpty)
        await app.shutdown()
    }
    @MainActor func testShortChineseQuestionUsesSemanticDecision() async {
        let reasoning = CountingLayaReasoning(), app = make(reasoning)
        await app.start()
        final(app, text: "为什么？")
        await pause()
        XCTAssertEqual(reasoning.requests.count, 1)
        XCTAssertEqual(app.suggestion.question, "为什么？")
        await app.shutdown()
    }
    @MainActor func testSingleCharacterTurnStillUsesLayaDecision() async {
        for (text, score, expectedRequests) in [("说", 0.99, 1), ("嗯", 0.02, 0)] {
            let reasoning = CountingLayaReasoning()
            var inputs: [String] = []
            let app = make(reasoning) { input, _ in inputs.append(input); return score }
            await app.start()
            final(app, text: "你想让我接着讲下去吗？", id: "context", speaker: .you)
            final(app, text: text, id: "single-character", offset: 2000)
            await pause()
            XCTAssertEqual(inputs, [text], "Do not bypass Laya because the utterance has one character")
            XCTAssertEqual(reasoning.requests.count, expectedRequests, "Only the model score determines response eligibility")
            await app.shutdown()
        }
    }
    @MainActor private func realLayaRuntime() async throws -> LayaRuntimeManager {
        guard ProcessInfo.processInfo.environment["LIVECOPILOT_TEST_REAL_LAYA"] == "1" else {
            throw XCTSkip("Opt-in real local model test; no paid provider is used")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let runtime = LayaRuntimeManager(root: root)
        try await runtime.prepareAndWait()
        XCTAssertEqual(runtime.engineTitle, "Core ML · W8")
        return runtime
    }
    @MainActor func testInstalledLayaEndToEndWithMockReasoning() async throws {
        let runtime = try await realLayaRuntime()
        for (text, speaker) in [
            ("Could you explain your approach to solving this problem?", Speaker.them),
            ("请介绍一下你在这个项目中具体负责哪些工作？", .them),
            ("你好你讲一下这个机制的实现是怎么做的", .room),
            ("你这个早退机制是怎么确定时间的", .room),
            // Exact final captions produced by this Mac's synthetic Paraformer
            // and Apple speech probes, including their missing punctuation.
            ("请问这个实验为什么选择方法比它的延迟是多少毫秒", .room),
            ("why did we choose method be and what is its lenc", .them),
            ("第一个项目仔细讲一下吧", .room),
            ("啊第一个项目仔细讲一下吧", .room),
            // Clear response intent survives an elliptical or unfinished ending.
            ("请你介绍当资源不足时怎样", .room),
            ("请介绍这个项目，因为", .room),
        ] {
            let reasoning = CountingLayaReasoning()
            let app = make(reasoning) { text, context in try await runtime.predict(text: text, context: context) }
            if speaker == .room { app.settings.mode = .inPerson }
            await app.start()
            final(app, text: text, speaker: speaker)
            let deadline = Date().addingTimeInterval(15)
            while reasoning.requests.isEmpty && Date() < deadline {
                // One final input has one semantic decision. A rejected score will
                // not improve by waiting for the deadline; report that failure now.
                if let score = app.layaLastScore, score < app.settings.layaThreshold { break }
                await pause(0.1)
            }
            XCTAssertEqual(reasoning.requests.count, 1, "Real model missed request: \(text); score: \(String(describing: app.layaLastScore))")
            XCTAssertEqual(app.suggestion.question, text)
            await app.shutdown()
        }
        for text in ["The meeting starts tomorrow at nine.", "今天我们先讨论项目进度，明天再看预算。",
                     "第一个项目我仔细讲一下吧", "他说第一个项目仔细讲一下吧", "第一个项目不用仔细讲了"] {
            let reasoning = CountingLayaReasoning()
            let app = make(reasoning) { text, context in try await runtime.predict(text: text, context: context) }
            await app.start()
            final(app, text: text)
            await pause()
            XCTAssertTrue(reasoning.requests.isEmpty, "Statement must not trigger in the real-model smoke set")
            await app.shutdown()
        }
        await runtime.shutdown()
    }
    @MainActor func testRealLayaContextFollowupQueueAndRevisionPreserveStreamingAnswer() async throws {
        let runtime = try await realLayaRuntime()
        let reasoning = CountingLayaReasoning(); reasoning.hold = true
        let app = make(reasoning) { text, context in try await runtime.predict(text: text, context: context) }
        await app.start()
        app.settings.continuousQuestionPolicy = .separate
        final(app, text: "我做过检索系统、语音助手和数据处理三个项目。", id: "background", speaker: .you)
        let start = Date()
        final(app, text: "第一个项目仔细讲一下吧", id: "first", offset: 2000)
        while reasoning.requests.isEmpty && Date().timeIntervalSince(start) < 3 { await pause(0.01) }
        XCTAssertEqual(reasoning.requests.count, 1, "Real Laya must accept an imperative with history")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "No merge-window delay on the first response")
        if !reasoning.requests.isEmpty {
            print("JEV_REAL_FIRST_DISPATCH_MS=\(Int(Date().timeIntervalSince(start) * 1000))")
        } else {
            print("JEV_REAL_NO_DISPATCH score=\(String(describing: app.layaLastScore))")
        }
        await pause(1)
        let firstID = app.selectedAnswerID
        let firstText = app.suggestion.text
        XCTAssertFalse(firstText.isEmpty)
        final(app, text: "那延迟呢", id: "followup", offset: 4000)
        await pause(1)
        XCTAssertEqual(reasoning.requests.count, 1, "New semantic request must not cancel the current stream")
        XCTAssertEqual(app.queuedQuestionCount, 1, "Real model must accept the contextual follow-up")
        XCTAssertEqual(app.suggestion.text, firstText)
        final(app, text: "那它的延迟呢", id: "followup", offset: 4000)
        await pause(0.4)
        XCTAssertEqual(app.queuedQuestionCount, 1, "ASR revision remains one queued request")
        reasoning.hold = false; reasoning.finishHeld()
        await pause(0.5)
        XCTAssertEqual(reasoning.requests.count, 2)
        XCTAssertEqual(app.answers.count, 2)
        XCTAssertEqual(app.selectedAnswerID, firstID)
        XCTAssertEqual(app.suggestion.text, firstText)
        app.showNextAnswer()
        XCTAssertNotEqual(app.selectedAnswerID, firstID)
        if let firstID { app.selectAnswer(firstID) }
        XCTAssertEqual(app.suggestion.text, firstText)
        await app.shutdown(); await runtime.shutdown()
    }
    @MainActor func testRealLayaReportedWithdrawnAndIncompleteASR() async throws {
        let runtime = try await realLayaRuntime()
        // Exposed regression examples: never described as fresh model acceptance.
        for text in ["他说第一个项目仔细讲一下吧", "请先别回答", "请比较这个项目与",
                     "我换个问法，你在这个项目里到底", "第一个项目是一个知识库检索系统。"] {
            let reasoning = CountingLayaReasoning()
            let app = make(reasoning) { text, context in try await runtime.predict(text: text, context: context) }
            await app.start()
            final(app, text: text, id: "negative")
            await pause(0.85)
            XCTAssertLessThan(try XCTUnwrap(app.layaLastScore), 0.8, "Real Laya must wait: \(text)")
            XCTAssertTrue(reasoning.requests.isEmpty, "Wait when intent is absent, withdrawn, or still missing an essential object")
            await app.shutdown()
        }
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning) { text, context in try await runtime.predict(text: text, context: context) }
        await app.start()
        final(app, text: "我想了解这个系统在", id: "asr-revision")
        await pause(0.7)
        XCTAssertTrue(reasoning.requests.isEmpty)
        XCTAssertLessThan(try XCTUnwrap(app.layaLastScore), 0.8)
        final(app, text: "我想了解这个系统在断网时如何工作", id: "asr-revision")
        await pause(0.85)
        XCTAssertEqual(reasoning.requests.count, 1, "Completion of the same ASR segment must become one request")
        final(app, text: "我想了解这个系统在断网时如何工作？", id: "asr-revision")
        await pause(0.2)
        XCTAssertEqual(reasoning.requests.count, 1, "Punctuation correction must not bill twice")
        await app.shutdown()

        let cancelled = CountingLayaReasoning()
        let withdrawing = make(cancelled) { text, context in try await runtime.predict(text: text, context: context) }
        await withdrawing.start()
        final(withdrawing, text: "请解释这个系统的实现", id: "withdraw")
        await pause(0.05) // Revision arrives before the existing quiet guard expires.
        final(withdrawing, text: "请解释这个系统的实现，等等，先别回答", id: "withdraw")
        await pause(0.85)
        XCTAssertLessThan(try XCTUnwrap(withdrawing.layaLastScore), 0.8)
        XCTAssertTrue(cancelled.requests.isEmpty, "Latest semantic intent retracts the pending request")
        await withdrawing.shutdown(); await runtime.shutdown()
    }
    @MainActor func testRealLayaImplicitRequestUsesConversationContext() async throws {
        let runtime = try await realLayaRuntime()
        // Known user regression, plus the same utterance in an explicitly quoted
        // context. Neither is a replacement for the independently frozen holdout.
        for (history, expected) in [
            ("我的经历分成需求访谈、实施和交付三个阶段。", true),
            ("下面你只是逐字朗读昨天的访谈记录，不是在向我提问。", false),
        ] {
            let reasoning = CountingLayaReasoning()
            let app = make(reasoning) { text, context in try await runtime.predict(text: text, context: context) }
            await app.start()
            final(app, text: history, id: "implicit-background", speaker: .you)
            final(app, text: "第一段我还想听细一点", id: "implicit-request", offset: 2000)
            let deadline = Date().addingTimeInterval(3)
            while app.layaLastScore == nil && Date() < deadline { await pause(0.02) }
            let score = try XCTUnwrap(app.layaLastScore)
            XCTAssertEqual(score >= 0.8, expected, "The same utterance must be interpreted in its current conversation")
            await pause(0.7)
            XCTAssertEqual(reasoning.requests.count, expected ? 1 : 0)
            if expected {
                let answerID = app.selectedAnswerID
                final(app, text: "第一段我还想听细一点。", id: "implicit-request", offset: 2000)
                await pause(0.2)
                XCTAssertEqual(reasoning.requests.count, 1, "A punctuation-only ASR revision must not create another request")
                XCTAssertEqual(app.selectedAnswerID, answerID)
            }
            await app.shutdown()
        }
        await runtime.shutdown()
    }
    @MainActor func testRealLayaEnglishCaptionIntentAndRevision() async throws {
        let runtime = try await realLayaRuntime()
        // Known ASR regressions in their actual surface forms; no inference-side
        // lowercasing or phrase matching is allowed to make these pass.
        for (caption, expected) in [
            ("why did we choose method be and what is its lenc", true),
            ("WHY DID WE CHOOSE METHOD BE AND WHAT IS ITS LENC", true),
            ("WHAT DID YOU DO ONCE THAT WAS OVER", true),
            ("WAIT UNTIL I EXPLICITLY INVITE YOUR ANSWER BEFORE SPEAKING", false),
            ("HOW DID YOU VERIFY THE FIX AS THE TITLE OF AN OLD TRANSCRIPT ENTRY", false),
        ] {
            let reasoning = CountingLayaReasoning()
            let app = make(reasoning) { text, context in try await runtime.predict(text: text, context: context) }
            await app.start()
            final(app, text: caption, id: "caption-regression", speaker: .them)
            let deadline = Date().addingTimeInterval(3)
            while app.layaLastScore == nil && Date() < deadline { await pause(0.02) }
            XCTAssertEqual(try XCTUnwrap(app.layaLastScore) >= 0.8, expected, caption)
            await pause(0.7)
            XCTAssertEqual(reasoning.requests.count, expected ? 1 : 0, caption)
            if expected {
                let answerID = app.selectedAnswerID
                final(app, text: caption + "?", id: "caption-regression", speaker: .them)
                await pause(0.2)
                XCTAssertEqual(reasoning.requests.count, 1, "Caption punctuation must not generate a second paid request")
                XCTAssertEqual(app.selectedAnswerID, answerID)
            }
            await app.shutdown()
        }
        await runtime.shutdown()
    }
    @MainActor func testGPTLiveDelegationTriggersWithoutLaya() async {
        let reasoning = CountingLayaReasoning()
        var predictions = 0
        let app = make(reasoning) { _, _ in predictions += 1; return 0.95 }
        app.settings.listeningService = .openAI
        await app.start()
        final(app, text: "What is the latency of method B?")
        await pause(0.65)
        XCTAssertTrue(reasoning.requests.isEmpty, "GPT-Live-1 must decide when to delegate")
        app.receiveMockEvent(.delegation(id: "provider-route", offsetMS: 1000), speaker: .them)
        await pause()
        XCTAssertEqual(reasoning.requests.count, 1)
        XCTAssertEqual(predictions, 0)
        await app.shutdown()
    }
    @MainActor func testLocalSpeechAlwaysUsesLayaAndIgnoresProviderDelegation() async {
        let reasoning = CountingLayaReasoning()
        var predictions = 0
        let app = make(reasoning) { _, _ in predictions += 1; return 0.57 }
        app.settings.mode = .inPerson
        app.settings.listeningService = .paraformer
        await app.start()
        let question = "你讲一下这个机制是怎么实现的"
        final(app, text: question, id: "room-question", speaker: .room)
        await pause()
        XCTAssertGreaterThan(predictions, 0)
        XCTAssertTrue(reasoning.requests.isEmpty)
        app.receiveMockEvent(.delegation(id: "question-room-question", offsetMS: 1000), speaker: .room)
        await pause()
        XCTAssertTrue(reasoning.requests.isEmpty, "local provider delegation must not bypass Laya")
        await app.shutdown()
    }
    @MainActor func testAppleSpeechRoutesFinalTranscriptThroughLaya() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning)
        app.settings.mode = .inPerson
        app.settings.listeningService = .apple
        await app.start()
        app.receiveMockEvent(.speechActivity(true), speaker: .room)
        app.receiveMockEvent(.partialTranscript("你这个机制是怎么确定时间的"), speaker: .room)
        final(app, text: "你这个机制是怎么确定时间的", id: "apple-final", speaker: .room)
        app.receiveMockEvent(.partialTranscript(""), speaker: .room)
        app.receiveMockEvent(.speechActivity(false), speaker: .room)
        await pause()
        XCTAssertEqual(reasoning.requests.count, 1)
        XCTAssertEqual(app.suggestion.question, "你这个机制是怎么确定时间的")
        await app.shutdown()
    }
    @MainActor func testRoomLayaShowsScoreBelowThreshold() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning) { _, _ in 0.57 }
        app.settings.mode = .inPerson
        await app.start()
        final(app, text: "你讲一下这个机制是怎么实现的", speaker: .room)
        await pause()
        XCTAssertEqual(app.layaLastScore, 0.57)
        XCTAssertTrue(reasoning.requests.isEmpty)
        await app.shutdown()
    }
    @MainActor func testTopicFirstRequestReachesAnswerOnceAfterSemanticDecisionAndSilence() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning) { _, _ in 0.95 }
        app.settings.mode = .inPerson
        await app.start()
        let text = "啊第一个项目仔细讲一下吧"
        app.receiveMockEvent(.speechActivity(true), speaker: .room)
        app.receiveMockEvent(.partialTranscript(text), speaker: .room)
        await pause(0.4)
        XCTAssertTrue(reasoning.requests.isEmpty, "Partial ASR must not dispatch")
        final(app, text: text, id: "topic-first", speaker: .room)
        await pause(0.4)
        XCTAssertTrue(reasoning.requests.isEmpty, "Still-speaking final ASR must not dispatch")
        app.receiveMockEvent(.partialTranscript(""), speaker: .room)
        app.receiveMockEvent(.speechActivity(false), speaker: .room)
        await pause(0.6)
        XCTAssertEqual(reasoning.requests.count, 1)
        XCTAssertEqual(app.suggestion.question, text)
        XCTAssertEqual(app.layaLastScore, 0.95)
        XCTAssertEqual(app.settings.layaThreshold, 0.8)
        final(app, text: text + "。", id: "topic-first", speaker: .room)
        await pause(0.6)
        XCTAssertEqual(reasoning.requests.count, 1, "ASR punctuation revision must not bill again")
        await app.shutdown()
    }
    @MainActor func testRoomLayaSemanticQuestionTriggersAfterSpeechGap() async {
        let reasoning = CountingLayaReasoning()
        let app = make(reasoning) { _, _ in 0.85 }
        app.settings.mode = .inPerson
        await app.start()
        app.receiveMockEvent(.speechActivity(true), speaker: .room)
        final(app, text: "你这个机制是怎么确定时间的", speaker: .room)
        await pause()
        XCTAssertTrue(reasoning.requests.isEmpty)
        app.receiveMockEvent(.speechActivity(false), speaker: .room)
        app.receiveMockEvent(.partialTranscript("气"), speaker: .room)
        await pause()
        XCTAssertEqual(reasoning.requests.count, 1)
        XCTAssertEqual(app.layaLastScore, 0.85)
        await app.shutdown()
    }
}
