import XCTest
import SwiftUI
@testable import LiveCopilot

final class AnalysisSelectionTests: XCTestCase {
    func testCompatiblePresetsUseDistinctCredentialScopesAndValidEndpoints() throws {
        var accounts = Set<String>()
        XCTAssertEqual(CompatibleServicePreset.all.count, 7)
        for preset in CompatibleServicePreset.all {
            var settings = AppSettings()
            settings.reasoningService = .compatible
            settings.compatibleBaseURL = preset.baseURL
            settings.compatiblePath = preset.path
            settings.compatibleModel = "test-model"
            let endpoint = try settings.compatibleEndpoint()
            XCTAssertEqual(endpoint.absoluteString, preset.baseURL + "/chat/completions")
            XCTAssertEqual(endpoint.scheme, "https")
            XCTAssertEqual(CompatibleServicePreset.matching(baseURL: preset.baseURL + "/", path: preset.path)?.id, preset.id)
            accounts.insert(try settings.analysisCredentialReference().account)
        }
        XCTAssertEqual(accounts.count, CompatibleServicePreset.all.count)
        XCTAssertNil(CompatibleServicePreset.matching(baseURL: "https://example.org/v1", path: "chat/completions"))
        XCTAssertNil(CompatibleServicePreset.matching(baseURL: "https://openrouter.ai/api/v1", path: "responses"))
    }

    func testBillingAuthenticationAndRateLimitRemainDistinctAndPrivate() throws {
        let cases: [(Int, String, OnboardingConnectionFailure)] = [
            (429, "insufficient_quota", .billing), (429, "credit_balance_exhausted", .billing),
            (400, "Arrearage", .billing), (403, "insufficient_balance", .billing),
            (402, "unknown_error", .billing), (429, "rate_limit_exceeded", .rateLimit),
            (401, "invalid_api_key", .authentication), (400, "expired_api_key", .authentication),
            (503, "server_error", .service)]
        for (status, code, expected) in cases {
            let body = try JSONSerialization.data(withJSONObject: ["error": ["code": code, "message": "sk-private-secret"]])
            let error = ServiceHTTPFailure(status: status, data: body)
            XCTAssertEqual(OnboardingConnectionFailure.classify(error), expected)
            XCTAssertEqual(OnboardingConnectionFailure.classify(CopilotError.message(error.localizedDescription)), expected)
            XCTAssertFalse(error.localizedDescription.contains("sk-private"))
            XCTAssertFalse(L10n.text(error.localizedDescription, language: .simplifiedChinese).contains("sk-private"))
        }
        let typed = Data(#"{"error":{"type":"insufficient_quota","code":null}}"#.utf8)
        XCTAssertEqual(ServiceHTTPFailure(status: 429, data: typed).kind, .billing)
        // Never infer lack of funds from a permission denial or an untrusted message.
        let arbitrary = Data(#"{"error":{"message":"expired_api_key insufficient_quota sk-private"}}"#.utf8)
        XCTAssertEqual(ServiceHTTPFailure(status: 403, data: arbitrary).kind, .permission)
        XCTAssertTrue(OnboardingConnectionFailure.authentication.detail(.simplifiedChinese).contains("过期"))
        XCTAssertTrue(OnboardingConnectionFailure.billing.detail(.simplifiedChinese).contains("充值"))
        XCTAssertFalse(OnboardingConnectionFailure.network.detail(.simplifiedChinese).contains("充值"))
    }

    func testEmbeddingAndStreamingErrorsPreserveProviderCodes() async throws {
        let body = Data(#"{"error":{"code":"insufficient_quota","message":"private-content"}}"#.utf8)
        let transport = CredentialFailureTransport(body: body)
        let embedding = OpenAIEmbeddingProvider(key: "fixture", model: "fixture", transport: transport)
        do { _ = try await embedding.embed(["Connection test"]); XCTFail("Unexpected success") }
        catch { XCTAssertEqual(OnboardingConnectionFailure.classify(error), .billing) }
        let reasoning = OpenAIReasoningProvider(key: "fixture", model: "gpt-6-sol", transport: transport)
        do { try await AnalysisConnectionProbe.run(provider: reasoning); XCTFail("Unexpected success") }
        catch { XCTAssertEqual(OnboardingConnectionFailure.classify(error), .billing) }
        let event: [String: Any] = ["type": "error", "error": ["code": "insufficient_quota", "message": "private-content"]]
        guard case .failed(let message) = LiveProtocol.parse(event, speaker: .them) else { return XCTFail("Missing failure") }
        XCTAssertEqual(OnboardingConnectionFailure.classify(CopilotError.message(message)), .billing)
        XCTAssertFalse(message.contains("private"))
    }

    @MainActor func testCredentialRowVisualAcceptance() async throws {
        let output = ProcessInfo.processInfo.environment["LIVECOPILOT_UI_ACCEPTANCE"] ?? ""
        guard !output.isEmpty, !output.hasPrefix("$(") else { throw XCTSkip("Opt-in credential rendering") }
        let root = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "LiveCopilot-Credential-Render-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppCoordinator(mock: true, emitMockConversation: false, mockDefaults: defaults, mockKnowledgeDirectory: root.appendingPathComponent(suite))
        app.settings.reasoningService = .separateOpenAI
        try await app.testAnalysisConnection()
        for language in [AppLanguage.simplifiedChinese, .english] {
            app.settings.language = language
            for width: CGFloat in [560, 740] {
                let view = VStack(alignment: .leading, spacing: 20) {
                    OnboardingServiceSection(number: 2, title: "API Key") {
                        CredentialEditor(coordinator: app, analysis: true, onboarding: true, analysisLayout: true)
                    }
                    OnboardingConnectionFeedback(language: language, testing: false, verified: false, saved: true, failure: .billing)
                    OnboardingConnectionFeedback(language: language, testing: false, verified: false, saved: true, failure: .authentication)
                }.padding(20).frame(width: width).background(Color.white).preferredColorScheme(.light)
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 540), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host; host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(80)); host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent("credentials-\(language.rawValue)-\(Int(width)).png"))
                window.orderOut(nil)
            }
        }
        await app.shutdown()
    }

    func testMetricDisplayPrecision() {
        XCTAssertEqual(MetricDisplayFormat.value("1.15", latency: true), "1.2")
        XCTAssertEqual(MetricDisplayFormat.value("2", latency: true), "2.0")
        XCTAssertEqual(MetricDisplayFormat.value("222.9", latency: false), "222")
        XCTAssertEqual(MetricDisplayFormat.value("1.15–3.45", latency: true), "1.2–3.5")
        XCTAssertNil(MetricDisplayFormat.value(nil, latency: true))
    }
    func testBlurDigitsOnlyChangeEditedPlacesWithThirtyMillisecondStagger() {
        let initial = NumericBlurTransition.slots("3.07", integerPlaces: 3)
        var transition = NumericBlurTransition(initial)
        XCTAssertFalse(transition.isActive(at: 10))
        transition.update(NumericBlurTransition.slots("1.13", integerPlaces: 3), at: 10, reduceMotion: false)
        XCTAssertEqual(transition.cells[2].start, 10)
        XCTAssertEqual(transition.cells[4].start, 10.03, accuracy: 0.000001)
        XCTAssertEqual(transition.cells[5].start, 10.06, accuracy: 0.000001)
        XCTAssertEqual(transition.cells[3].glyphs(at: 10.1).map(\.character), ["."])
        XCTAssertEqual(transition.cells[3].glyphs(at: 10.1).first?.blur, 0)
        let halfway = transition.cells[2].glyphs(at: 10.125)
        XCTAssertEqual(halfway.map(\.character), ["3", "1"])
        XCTAssertEqual(halfway.reduce(0) { $0 + $1.opacity }, 1, accuracy: 0.000001)
        XCTAssertTrue(halfway.allSatisfy { $0.opacity > 0 && $0.opacity < 1 && $0.blur > 0 })
        XCTAssertEqual(transition.cells[4].glyphs(at: 10.02).map(\.character), ["0"], "Later characters remain untouched during their delay")
        XCTAssertTrue(transition.isActive(at: 10.30))
        XCTAssertFalse(transition.isActive(at: 10.32))
        let finished = transition.cells.flatMap { $0.glyphs(at: 10.32) }
        XCTAssertEqual(String(finished.map(\.character)), "1.13")
        XCTAssertTrue(finished.allSatisfy { $0.opacity == 1 && $0.blur == 0 })
        let starts = transition.cells.map(\.start)
        transition.update(NumericBlurTransition.slots("1.13", integerPlaces: 3), at: 11, reduceMotion: false)
        XCTAssertEqual(transition.cells.map(\.start), starts, "Unchanged numbers never replay their animation")
    }

    func testBlurDigitsKeepDecimalPositionsAndSurviveRapidChangesAndReducedMotion() {
        let short = NumericBlurTransition.slots("9.99", integerPlaces: 3)
        let long = NumericBlurTransition.slots("100.00", integerPlaces: 3)
        XCTAssertEqual(short.count, long.count)
        XCTAssertEqual(short.firstIndex(of: "."), long.firstIndex(of: "."))
        var transition = NumericBlurTransition(short)
        transition.update(long, at: 20, reduceMotion: false)
        let before = transition.cells[2].glyphs(at: 20.12)
        transition.update(NumericBlurTransition.slots("111.11", integerPlaces: 3), at: 20.12, reduceMotion: false)
        let after = transition.cells[2].glyphs(at: 20.12)
        XCTAssertEqual(before.map(\.character), after.map(\.character))
        XCTAssertEqual(before.map(\.opacity), after.map(\.opacity), "An interrupted change starts at the visible composite")
        XCTAssertEqual(before.map(\.blur), after.map(\.blur))
        transition.update(NumericBlurTransition.slots("0.67", integerPlaces: 3), at: 20.13, reduceMotion: true)
        XCTAssertFalse(transition.isActive(at: 20.13))
        let settled = transition.cells.flatMap { $0.glyphs(at: 20.13) }
        XCTAssertEqual(String(settled.map(\.character)), "0.67")
        XCTAssertTrue(settled.allSatisfy { $0.opacity == 1 && $0.blur == 0 })
    }

    @MainActor func testBlurAnimationAndCapabilityBadgesRender() async throws {
        let output = ProcessInfo.processInfo.environment["LIVECOPILOT_UI_ACCEPTANCE"] ?? ""
        guard !output.isEmpty, !output.hasPrefix("$(") else { throw XCTSkip("Opt-in animation rendering") }
        let root = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Check the number itself, not just its fixed-size containing window.
        for size in [CGFloat(14), 21, 28] {
            let compact = NSHostingView(rootView: StaggeredBlurNumber("3.07", prefix: "≈ ", suffix: " s", size: size, leadingAligned: true))
            let expanded = NSHostingView(rootView: StaggeredBlurNumber("320.85", prefix: "≈ ", suffix: " s", size: size, leadingAligned: true))
            XCTAssertEqual(compact.fittingSize, expanded.fittingSize)
        }
        let values = BlurNumberPreviewValues()
        let host = NSHostingView(rootView: BlurNumberPreview(values: values))
        let window = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 440, height: 210), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host; window.orderFrontRegardless()
        defer { window.close() }
        func capture(_ name: String) throws {
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent(name + ".png"))
        }
        try await Task.sleep(for: .milliseconds(100))
        try capture("blur-initial")
        let initialSize = host.fittingSize
        values.number = "1.13"
        for (name, wait) in [("blur-030ms", 30), ("blur-100ms", 70), ("blur-200ms", 100), ("blur-complete", 220)] {
            try await Task.sleep(for: .milliseconds(wait))
            try capture(name)
            XCTAssertEqual(host.fittingSize, initialSize, "Character changes must not change the layout")
        }
        values.number = "320.85"
        try await Task.sleep(for: .milliseconds(40))
        values.number = "2.75"
        try await Task.sleep(for: .milliseconds(420))
        XCTAssertEqual(host.fittingSize, initialSize, "Changing digit counts keeps the same width and baseline")
        try capture("blur-interrupted-complete")
    }

    func testExplicitProviderChoiceAppliesRecommendationWithoutChangingEndpoint() throws {
        var settings = AppSettings()
        settings.reasoningModel = "gpt-6.1-sol"; settings.reasoningEffort = "high"; settings.openAIProcessing = .fast
        settings.glmConnection.baseURL = "https://api.z.ai/api/paas/v4"
        settings.glmConnection.model = "glm-5.3-flash"; settings.glmConnection.thinking = .max
        settings.selectRecommendedAnalysisService(.glm)
        XCTAssertEqual(settings.analysisModel, "glm-5.3-flashx")
        XCTAssertEqual(settings.analysisThinking, .low)
        XCTAssertTrue(settings.usesRecommendedAnalysis)
        XCTAssertEqual(settings.glmConnection.baseURL, "https://api.z.ai/api/paas/v4")
        settings.selectRecommendedAnalysisService(.separateOpenAI)
        XCTAssertEqual(settings.analysisModel, "gpt-6-sol")
        XCTAssertEqual(settings.analysisThinking, .disabled)
        XCTAssertEqual(settings.openAIProcessing, .fast)
        settings.selectAnalysisModel("gpt-6-sol"); settings.analysisThinking = .high
        settings.openAIProcessing = .fast
        let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored, settings, "Reopening keeps the manually chosen configuration")
        XCTAssertFalse(restored.usesRecommendedAnalysis)
    }

    func testFastSelectionControlsWireTierPricingAndReferenceData() throws {
        let answer = AnswerRequest(query: .formulate(question: "What is a cache?", context: ""), conversation: "", scenario: .interview, sources: [])
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(settings.openAIProcessing, .standard)
        for model in ["gpt-6-luna", "gpt-6-sol", "gpt-6.1-sol"] {
            settings.selectAnalysisService(.separateOpenAI); settings.selectAnalysisModel(model)
            for fast in [false, true] {
                settings.openAIProcessing = fast ? .fast : .standard
                let provider = try XCTUnwrap(ReasoningProviderFactory.make(settings: settings, liveKey: nil, analysisKey: "fixture") as? OpenAIReasoningProvider)
                let request = try provider.httpRequest(answer)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
                XCTAssertEqual(body["service_tier"] as? String, fast ? "fast" : "default")
                XCTAssertEqual((body["reasoning"] as? [String: String])?["effort"], model == "gpt-6.1-sol" ? "low" : "none")
                let price = try XCTUnwrap(AnalysisPricing.display(settings))
                XCTAssertEqual(price.quote.input, model == "gpt-6-luna" ? (fast ? 0.2 : 0.1) : (fast ? 4 : 2))
                XCTAssertEqual(price.quote.output, model == "gpt-6-luna" ? (fast ? 1 : 0.5) : (fast ? 20 : 10))
                if fast { XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample) }
                else { XCTAssertNotNil(AnalysisPerformance.selection(settings).matchingSample) }
            }
        }
        settings.selectAnalysisModel("unknown-model")
        XCTAssertFalse(settings.usesOpenAIFast, "Unverified custom model IDs must not receive Fast")
        settings.selectAnalysisService(.deepSeek)
        let provider = try XCTUnwrap(ReasoningProviderFactory.make(settings: settings, liveKey: nil, analysisKey: "fixture") as? ChatCompletionsProvider)
        let request = try provider.httpRequest(answer)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertNil(body["service_tier"], "OpenAI's setting must not leak into other services")
        XCTAssertNotNil(AnalysisPerformance.selection(settings).matchingSample)
    }

    func testReasoningMenuGroupsKeepOnlyRealCapabilities() {
        for model in AnalysisModelCatalog.models {
            let simple = model.modes.filter { !$0.isAdvanced }
            let advanced = model.modes.filter(\.isAdvanced)
            XCTAssertTrue(simple.allSatisfy { [.modelDefault, .disabled, .low, .enabled].contains($0) })
            XCTAssertTrue(advanced.allSatisfy { [.medium, .high, .xhigh, .max].contains($0) })
            XCTAssertEqual(Set(simple + advanced), Set(model.modes))
        }
        XCTAssertEqual(AnalysisThinking.disabled.menuName, "Off")
        XCTAssertEqual(AnalysisModelCatalog.model("kimi-k2.6", service: .kimi)?.modes.filter { !$0.isAdvanced }, [.disabled, .enabled])
        XCTAssertFalse(AnalysisModelCatalog.model("gpt-6.1-sol", service: .separateOpenAI)!.modes.contains(.disabled))
    }

    func testOnboardingRecommendationsAndCustomModelsSurviveProviderSwitches() throws {
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(settings.reasoningModel, "gpt-6-sol")
        settings.selectAnalysisModel("my-deployment-2026")
        settings.selectAnalysisService(.deepSeek)
        settings.selectAnalysisModel("deepseek-user-selected")
        settings.selectAnalysisService(.qwen)
        settings.selectAnalysisService(.separateOpenAI)
        XCTAssertEqual(settings.reasoningModel, "my-deployment-2026")
        settings.selectAnalysisService(.deepSeek)
        XCTAssertEqual(settings.analysisModel, "deepseek-user-selected")
        let credential = try settings.analysisCredentialReference()
        settings.applyAnalysisRecommendation()
        XCTAssertEqual(settings.analysisModel, "deepseek-flash")
        XCTAssertEqual(try settings.analysisCredentialReference(), credential)
        settings.selectAnalysisService(.separateOpenAI); settings.applyAnalysisRecommendation()
        XCTAssertEqual(settings.reasoningModel, "gpt-6-sol")
        XCTAssertEqual(settings.reasoningEffort, "none")
        XCTAssertEqual(settings.openAIProcessing, .fast)
        settings.selectAnalysisModel("gpt-6.1-sol")
        XCTAssertEqual(settings.reasoningModel, "gpt-6.1-sol")
        let saved = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(saved.reasoningModel, "gpt-6.1-sol", "Reopening must not replace the saved model with Luna")
        XCTAssertEqual(OnboardingAnalysisChoice.displayName(saved), "GPT-6.1 Sol")
    }

    func testOnboardingEffortOptionsRespectProviderCapabilities() {
        var settings = AppSettings()
        XCTAssertTrue(settings.reasoningService.availableThinkingModes(for: settings.analysisModel).contains(.disabled))
        settings.analysisThinking = .disabled
        XCTAssertEqual(settings.reasoningEffort, "none")
        settings.selectAnalysisModel("gpt-6.1-sol")
        XCTAssertFalse(settings.reasoningService.availableThinkingModes(for: settings.analysisModel).contains(.disabled))
        XCTAssertEqual(settings.reasoningEffort, "low")
        for model in AnalysisModelCatalog.models {
            settings.selectAnalysisService(model.service); settings.selectAnalysisModel(model.id)
            let oldKey = try? settings.analysisCredentialReference()
            for option in model.modes {
                settings.analysisThinking = option
                XCTAssertEqual(settings.analysisThinking, option)
                XCTAssertEqual(try? settings.analysisCredentialReference(), oldKey)
            }
        }
    }

    func testFirstWordsNeverBorrowReasoningTokenLatency() {
        var settings = AppSettings()
        settings.selectAnalysisModel("gpt-6-luna")
        settings.openAIProcessing = .standard
        settings.analysisThinking = .low
        let luna = AnalysisPerformance.selection(settings).matchingSample
        XCTAssertEqual(luna?.tokensPerSecond, 133)
        XCTAssertNil(luna?.firstAnswerSeconds, "Published TTFT is not verified TTFA")
        settings.selectAnalysisService(.deepSeek)
        settings.analysisThinking = .low
        XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample?.firstAnswerSeconds)
        settings.deepSeekEffort = "none"
        XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.firstAnswerSeconds, 1.15)
        settings.deepSeekEffort = "medium"
        XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.effort, "high", "A documented alias must match the actual request")
        settings.selectAnalysisService(.compatible)
        settings.compatibleModel = "deepseek-flash"
        XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample)
    }

    func testConnectionFeedbackUsesRealTransportErrorCategories() {
        for (status, expected) in [(401, OnboardingConnectionFailure.authentication), (403, .permission), (402, .billing),
                                   (404, .model), (422, .parameters), (429, .rateLimit), (503, .service)] {
            XCTAssertThrowsError(try OpenAIHTTP.check(status)) {
                XCTAssertEqual(OnboardingConnectionFailure.classify($0), expected)
            }
        }
        XCTAssertEqual(OnboardingConnectionFailure.classify(URLError(.notConnectedToInternet)), .network)
        XCTAssertEqual(OnboardingConnectionFailure.classify(URLError(.timedOut)), .timeout)
        XCTAssertEqual(OnboardingConnectionFailure.classify(CopilotError.message("arbitrary server failure")), .service)
    }

    @MainActor func testConnectionFailureCannotMarkCurrentConfigurationVerified() async throws {
        let suite = "LiveCopilot-Service-Failure-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let app = AppCoordinator(mock: true, mockReasoning: FailedServiceProbe(), emitMockConversation: false,
                                 mockDefaults: defaults, mockKnowledgeDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        do { try await app.testAnalysisConnection(); XCTFail("Expected network failure") }
        catch { XCTAssertEqual(OnboardingConnectionFailure.classify(error), .network) }
        XCTAssertFalse(app.isAnalysisConnectionVerified)
        XCTAssertFalse(app.testingAnalysisConnection)
        XCTAssertEqual(app.analysisConnectionFailure, .network)
        app.settings.reasoningModel = "changed-model"
        XCTAssertNil(app.analysisConnectionFailure)
        app.onboarding.state.step = .analysis
        app.onboarding.state.advance()
        XCTAssertEqual(app.onboarding.state.step, .ready, "A failed connection must not trap the user")
        await app.shutdown(); defaults.removePersistentDomain(forName: suite)
    }

    @MainActor func testAnswerServiceStatesRenderAtSupportedSizes() async throws {
        let output = ProcessInfo.processInfo.environment["LIVECOPILOT_UI_ACCEPTANCE"] ?? ""
        guard !output.isEmpty, !output.hasPrefix("$(") else { throw XCTSkip("Opt-in page rendering") }
        let root = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for language in [AppLanguage.simplifiedChinese, .english] {
            let suite = "LiveCopilot-Service-Render-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let app = AppCoordinator(mock: true, emitMockConversation: false, mockDefaults: defaults, mockKnowledgeDirectory: root.appendingPathComponent(suite))
            app.settings.language = language; app.onboarding.state.step = .analysis
            app.hasAPIKey = false
            for size in [NSSize(width: 1040, height: 660), NSSize(width: 1280, height: 800), NSSize(width: 1280, height: 1120)] {
                let host = NSHostingView(rootView: OnboardingView(coordinator: app, close: {}, beginListening: {}, beginTyping: {}))
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host; host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(80)); host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.bounds.size, size)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: root.appendingPathComponent("service-\(language.rawValue)-\(Int(size.width))-\(Int(size.height)).png"))
                window.orderOut(nil)
            }
            for service in [ReasoningService.deepSeek, .qwen, .glm, .kimi, .compatible, .separateOpenAI] {
                app.settings.selectRecommendedAnalysisService(service)
                app.settings.openAIProcessing = service == .separateOpenAI ? .fast : .standard
                let host = NSHostingView(rootView: OnboardingView(coordinator: app, close: {}, beginListening: {}, beginTyping: {}))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 660), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host; host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(80)); host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: root.appendingPathComponent("service-\(language.rawValue)-\(service.rawValue).png"))
                window.orderOut(nil)
            }
            let states = VStack(alignment: .leading, spacing: 18) {
                AnalysisPerformanceCard(settings: app.settings, onboarding: true)
                OnboardingServiceSection(number: 4, title: "API Key") {
                    CredentialEditor(coordinator: app, analysis: false, onboarding: true)
                    OnboardingConnectionFeedback(language: language, testing: false, verified: false, saved: false)
                }
                OnboardingConnectionFeedback(language: language, testing: false, verified: false, saved: true)
                OnboardingConnectionFeedback(language: language, testing: true, verified: false, saved: true)
                OnboardingConnectionFeedback(language: language, testing: false, verified: true, saved: true)
                OnboardingConnectionFeedback(language: language, testing: false, verified: false, saved: true, failure: .permission)
                OnboardingConnectionFeedback(language: language, testing: false, verified: false, saved: true, failure: .model)
                OnboardingConnectionFeedback(language: language, testing: false, verified: false, saved: true, failure: .network)
            }.padding(18).frame(width: 600).background(Color.white).preferredColorScheme(.light)
            let host = NSHostingView(rootView: states)
            host.setFrameSize(NSSize(width: 600, height: host.fittingSize.height)); host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: root.appendingPathComponent("service-states-\(language.rawValue).png"))
            await app.shutdown(); defaults.removePersistentDomain(forName: suite)
        }
    }

    func testProviderSwitchRestoresEffortAndModelChangeResetsIt() throws {
        var settings = AppSettings()
        settings.reasoningEffort = "high"
        settings.selectAnalysisService(.sharedOpenAI)
        XCTAssertEqual(settings.reasoningEffort, "high")
        settings.selectAnalysisService(.deepSeek)
        settings.deepSeekEffort = "max"
        settings.selectAnalysisService(.qwen)
        XCTAssertEqual(settings.qwenConnection.thinking, .disabled)
        settings.qwenConnection.thinking = .xhigh
        settings.selectAnalysisService(.glm)
        XCTAssertEqual(settings.glmConnection.thinking, .low)
        settings.glmConnection.thinking = .max
        settings.selectAnalysisService(.kimi)
        XCTAssertEqual(settings.kimiConnection.thinking, .low)
        settings.selectAnalysisModel("kimi-k3")
        XCTAssertEqual(settings.kimiConnection.thinking, .low)
        settings.selectAnalysisService(.deepSeek)
        XCTAssertEqual(settings.deepSeekEffort, "max")
        settings.selectAnalysisService(.qwen)
        XCTAssertEqual(settings.qwenConnection.thinking, .xhigh)
        settings.selectAnalysisService(.glm)
        XCTAssertEqual(settings.glmConnection.thinking, .max)
        settings.selectAnalysisService(.separateOpenAI)
        XCTAssertEqual(settings.reasoningEffort, "high")
        settings.reasoningEffort = "high"
        settings.selectAnalysisModel(AppSettings.defaultReasoningModel)
        XCTAssertEqual(settings.reasoningEffort, "high")
        settings.selectAnalysisModel("gpt-6-luna")
        XCTAssertEqual(settings.reasoningEffort, "none")
        settings.reasoningEffort = "medium"
        let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored, settings)
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"reasoningEffort":"high","qwenConnection":{"baseURL":"https://dashscope.aliyuncs.com/compatible-mode/v1","model":"qwen3.8-flash","thinking":"disabled"}}"#.utf8))
        XCTAssertEqual(legacy.reasoningEffort, "high")
        XCTAssertEqual(legacy.qwenConnection.thinking, .disabled)
    }

    func testLowEffortUsesEachVendorWireFormatAndKeepsCredentialIdentity() throws {
        let answer = AnswerRequest(query: .formulate(question: "What is a cache?", context: ""), conversation: "", scenario: .interview, sources: [])
        for service in [ReasoningService.deepSeek, .qwen, .glm, .kimi] {
            var settings = AppSettings()
            settings.selectAnalysisService(service)
            if service == .kimi { settings.selectAnalysisModel("kimi-k3") }
            settings.analysisThinking = .low
            let credential = try settings.analysisCredentialReference()
            let provider = try XCTUnwrap(ReasoningProviderFactory.make(settings: settings, liveKey: "never-use", analysisKey: "fixture") as? ChatCompletionsProvider)
            let request = try provider.httpRequest(answer)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
            XCTAssertEqual(body["reasoning_effort"] as? String, "low")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            XCTAssertEqual(body["stream"] as? Bool, true)
            XCTAssertNil(body["temperature"])
            XCTAssertNil(body["thinking_budget"])
            if service == .qwen {
                XCTAssertEqual(body["enable_thinking"] as? Bool, true)
                XCTAssertNil(body["thinking"])
            } else if service == .kimi {
                XCTAssertNil(body["thinking"], "K3 must not receive the K2 thinking toggle")
            } else {
                XCTAssertEqual((body["thinking"] as? [String: String])?["type"], "enabled")
            }
            settings.selectAnalysisModel(service == .kimi ? "kimi-k2.6" : settings.analysisModel)
            XCTAssertEqual(try settings.analysisCredentialReference(), credential)
        }
        XCTAssertEqual(ReasoningService.kimi.normalizedThinking(.low, model: "kimi-k2.6"), .enabled)
        XCTAssertEqual(ReasoningService.glm.normalizedThinking(.disabled, model: "glm-5.3-flash"), .low)
        XCTAssertEqual(ReasoningService.qwen.defaultThinking(for: "unknown-model"), .modelDefault)
    }

    func testMetricsCannotBorrowOtherModelEffortOrRoute() {
        var settings = AppSettings()
        settings.reasoningModel = "gpt-6.1-sol"
        settings.openAIProcessing = .standard
        let initial = AnalysisPerformance.selection(settings)
        XCTAssertTrue(initial.matchesConfiguration)
        XCTAssertEqual(initial.matchingSample?.firstTokenSeconds, 3.04)
        XCTAssertEqual(initial.matchingSample?.tokensPerSecond, 51.3)
        settings.reasoningEffort = "high"
        XCTAssertTrue(AnalysisPerformance.selection(settings).matchesConfiguration)
        XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.effort, "high")
        settings.reasoningModel = "gpt-6.1-sol-pro"
        XCTAssertNil(AnalysisPerformance.selection(settings).sample)
        settings.selectAnalysisService(.deepSeek); settings.analysisThinking = .low
        let deepSeek = AnalysisPerformance.selection(settings)
        XCTAssertTrue(deepSeek.matchesConfiguration)
        XCTAssertEqual(deepSeek.matchingSample?.effort, "low")
        XCTAssertEqual(deepSeek.matchingSample?.source, "OpenRouter")
        XCTAssertEqual(deepSeek.matchingSample?.firstTokenSeconds, 1.13)
        XCTAssertEqual(deepSeek.matchingSample?.tokensPerSecond, 153)
        settings.deepSeekEffort = "max"
        XCTAssertTrue(AnalysisPerformance.selection(settings).matchesConfiguration)
        XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.tokensPerSecond, 217)
        settings.selectAnalysisService(.qwen); settings.analysisThinking = .low
        XCTAssertTrue(AnalysisPerformance.selection(settings).matchingSample?.productReference == true)
        XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.firstTokenSeconds, 2)
        settings.selectAnalysisService(.kimi); settings.selectAnalysisModel("kimi-k2.6")
        XCTAssertTrue(AnalysisPerformance.selection(settings).matchesConfiguration)
        settings.kimiConnection.baseURL = "https://custom.example/v1"
        XCTAssertFalse(AnalysisPerformance.selection(settings).matchesConfiguration)
        XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample)
        settings.selectAnalysisService(.compatible)
        settings.compatibleModel = "gpt-6.1-sol"
        XCTAssertNil(AnalysisPerformance.selection(settings).sample)
        XCTAssertTrue(AnalysisPerformance.samples.allSatisfy {
            $0.firstTokenSeconds > 0 && $0.tokensPerSecond > 0 && ($0.productReference || $0.url.hasPrefix("https://")) && !$0.capturedAt.isEmpty
        })
    }

    func testExpandedMetricsAreEffortSpecificAndRejectCustomRoutes() {
        var settings = AppSettings()
        settings.openAIProcessing = .standard
        for model in ["gpt-6.1-sol", "gpt-6-sol"] {
            settings.reasoningModel = model
            for effort in ["low", "medium", "high", "xhigh", "max"] {
                settings.reasoningEffort = effort
                XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.effort, effort)
            }
        }
        for service in [ReasoningService.deepSeek, .glm, .kimi] {
            settings.selectAnalysisService(service)
            if service == .kimi { settings.selectAnalysisModel("kimi-k3") }
            if service == .glm { settings.selectAnalysisModel("glm-5.3-flash") }
            for effort in ["low", "high", "max"] {
                if service == .deepSeek { settings.deepSeekEffort = effort }
                else { settings.presetConnection?.thinking = AnalysisThinking(rawValue: effort)! }
                XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.effort, effort)
            }
        }
        settings.selectAnalysisService(.glm)
        settings.glmConnection.baseURL = "https://custom.example/v1"
        XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample)
        settings.selectAnalysisService(.qwen)
        for mode in [AnalysisThinking.medium, .xhigh] {
            settings.qwenConnection.thinking = mode
            XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample, "Unsegmented data must not masquerade as a specific effort")
        }
        let keys = AnalysisPerformance.samples.map { "\($0.service.rawValue)|\($0.model)|\($0.route)|\($0.effort)|\($0.processing.rawValue)" }
        XCTAssertEqual(Set(keys).count, keys.count)
    }

    @MainActor func testSelectionPersistsThroughCoordinatorRestart() async throws {
        let suite = "LiveCopilot-Analysis-Selection-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let first = AppCoordinator(mock: true, emitMockConversation: false, mockDefaults: defaults, mockKnowledgeDirectory: directory)
        first.settings.selectAnalysisService(.glm)
        XCTAssertEqual(first.settings.glmConnection.thinking, .low)
        first.settings.glmConnection.thinking = .high
        await first.shutdown()
        let second = AppCoordinator(mock: true, emitMockConversation: false, mockDefaults: defaults, mockKnowledgeDirectory: directory)
        XCTAssertEqual(second.settings.glmConnection.thinking, .high)
        second.settings.selectAnalysisService(.qwen)
        second.settings.selectAnalysisService(.glm)
        XCTAssertEqual(second.settings.glmConnection.thinking, .high)
        XCTAssertEqual(AppSettings.load(defaults: defaults).glmConnection.thinking, .high)
        await second.shutdown()
    }

    @MainActor func testRenderPerformanceCards() async throws {
        let output = ProcessInfo.processInfo.environment["LIVECOPILOT_UI_ACCEPTANCE"] ?? ""
        guard !output.isEmpty, !output.hasPrefix("$(") else { throw XCTSkip("Opt-in component rendering") }
        let root = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for language in [AppLanguage.simplifiedChinese, .english] {
            for service in [ReasoningService.separateOpenAI, .deepSeek, .qwen, .glm, .kimi, .compatible] {
                var settings = AppSettings()
                settings.language = language; settings.selectAnalysisService(service)
                let host = NSHostingView(rootView: AnalysisPerformanceCard(settings: settings).padding(16).frame(width: 470)
                    .background(Color.white).preferredColorScheme(.light))
                host.setFrameSize(NSSize(width: 470, height: host.fittingSize.height))
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: root.appendingPathComponent("performance-\(language.rawValue)-\(service.rawValue).png"))
                XCTAssertLessThan(host.bounds.height, 420)
            }
            let suite = "LiveCopilot-Performance-Render-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let app = AppCoordinator(mock: true, emitMockConversation: false, mockDefaults: defaults,
                                     mockKnowledgeDirectory: root.appendingPathComponent(suite))
            app.settings.language = language
            app.settings.selectAnalysisService(.deepSeek)
            app.onboarding.state.step = .analysis
            let host = NSHostingView(rootView: OnboardingView(coordinator: app, close: {}, beginListening: {}, beginTyping: {}))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 668), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: root.appendingPathComponent("analysis-onboarding-\(language.rawValue).png"))
            window.orderOut(nil)
            await app.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
    }
}

private struct FailedServiceProbe: ReasoningProvider {
    func stream(_ request: AnswerRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish(throwing: URLError(.notConnectedToInternet)) }
    }
}

extension AnalysisSelectionTests {
    func testMetricRatingBoundariesAndInvalidReferences() throws {
        XCTAssertEqual(AnalysisMetricTier.latency(1.5), .fast)
        XCTAssertEqual(AnalysisMetricTier.latency(1.5001), .steady)
        XCTAssertEqual(AnalysisMetricTier.latency(3.5), .steady)
        XCTAssertEqual(AnalysisMetricTier.latency(3.5001), .slow)
        XCTAssertEqual(AnalysisMetricTier.generation(100), .fast)
        XCTAssertEqual(AnalysisMetricTier.generation(99.99), .steady)
        XCTAssertEqual(AnalysisMetricTier.generation(50), .steady)
        XCTAssertEqual(AnalysisMetricTier.generation(49.99), .slow)
        XCTAssertNil(AnalysisMetricTier.latency(nil))
        XCTAssertNil(AnalysisMetricTier.latency(-1))
        XCTAssertNil(AnalysisMetricTier.generation(0))
        XCTAssertNil(AnalysisMetricTier.latency(.infinity))
        XCTAssertNil(AnalysisMetricTier.generation(.nan))
        for (currency, cheap, moderate) in [(AnalysisCurrency.cny, 10.0, 70.0), (.usd, 1.5, 10.0)] {
            XCTAssertEqual(AnalysisMetricTier.price(cheap, currency: currency), .inexpensive)
            XCTAssertEqual(AnalysisMetricTier.price(cheap + 0.01, currency: currency), .moderatePrice)
            XCTAssertEqual(AnalysisMetricTier.price(moderate, currency: currency), .moderatePrice)
            XCTAssertEqual(AnalysisMetricTier.price(moderate + 0.01, currency: currency), .expensive)
            XCTAssertNil(AnalysisMetricTier.price(.nan, currency: currency))
        }
        // Rated on the provider's quote, not the converted display: GPT-6.1 Terra (USD 5 output)
        // stays moderate even when the Chinese interface shows it in CNY (about ¥67).
        var settings = AppSettings(); settings.language = .simplifiedChinese
        settings.selectRecommendedAnalysisService(.separateOpenAI); settings.selectAnalysisModel("gpt-6.1-terra")
        let price = try XCTUnwrap(AnalysisPricing.display(settings))
        XCTAssertEqual(price.quote.currency, .usd)
        XCTAssertEqual(AnalysisMetricTier.price(price.quote.output, currency: price.quote.currency), .moderatePrice)
    }

    func testEstimatedRatingsDoNotInventAPointValueOrHideUncertainty() {
        XCTAssertEqual(AnalysisMetricTier.range("0.9–2.5", classify: AnalysisMetricTier.latency), .uncertain)
        XCTAssertEqual(AnalysisMetricTier.range("100–184", classify: AnalysisMetricTier.generation), .fast)
        XCTAssertEqual(AnalysisMetricTier.range("55.8–152.3", classify: AnalysisMetricTier.latency), .slow)
        XCTAssertEqual(AnalysisMetricTier.range("1.52", classify: AnalysisMetricTier.latency), .steady,
                       "Classify the numeric value, not the model names in editorial examples")
        for invalid in ["", "N/A", "3–1", "NaN", "1–2–3", "-2–1"] {
            XCTAssertNil(AnalysisMetricTier.range(invalid, classify: AnalysisMetricTier.latency))
        }
        for row in AnalysisConfigurations.all {
            XCTAssertNotNil(AnalysisMetricTier.range(row.ttft, classify: AnalysisMetricTier.latency), row.label)
            XCTAssertNotNil(AnalysisMetricTier.range(row.speed, classify: AnalysisMetricTier.generation), row.label)
        }
        // Fast and Ultrafast estimates must never be slower in tok/s or higher in TTFT than Standard.
        let byKey = Dictionary(uniqueKeysWithValues: AnalysisConfigurations.all.map { ("\($0.model)|\($0.thinking.rawValue)|\($0.processing.rawValue)", $0) })
        for row in AnalysisConfigurations.all where row.processing != .standard {
            let std = byKey["\(row.model)|\(row.thinking.rawValue)|standard"]
            XCTAssertNotNil(std, row.label)
            if let std,
               let stdTTFT = AnalysisMetricTier.bounds(std.ttft),
               let stdSpeed = AnalysisMetricTier.bounds(std.speed),
               let rowTTFT = AnalysisMetricTier.bounds(row.ttft),
               let rowSpeed = AnalysisMetricTier.bounds(row.speed) {
                XCTAssertLessThanOrEqual(rowTTFT.upperBound, stdTTFT.upperBound, "\(row.label) TTFT must not exceed Standard")
                XCTAssertGreaterThanOrEqual(rowSpeed.lowerBound, stdSpeed.lowerBound, "\(row.label) speed must not be slower than Standard")
            }
            if row.processing == .ultrafast, let fast = byKey["\(row.model)|\(row.thinking.rawValue)|fast"],
               let fastTTFT = AnalysisMetricTier.bounds(fast.ttft),
               let fastSpeed = AnalysisMetricTier.bounds(fast.speed),
               let ultraTTFT = AnalysisMetricTier.bounds(row.ttft),
               let ultraSpeed = AnalysisMetricTier.bounds(row.speed) {
                XCTAssertLessThanOrEqual(ultraTTFT.upperBound, fastTTFT.upperBound, "\(row.label) TTFT must not exceed Fast")
                XCTAssertGreaterThanOrEqual(ultraSpeed.lowerBound, fastSpeed.lowerBound, "\(row.label) speed must not be slower than Fast")
            }
        }
        // Derived estimates for newer OpenAI models (gpt-6.2-sol, gpt-6.1-terra) are also strictly faster than Standard.
        var settings = AppSettings()
        settings.selectAnalysisService(.separateOpenAI)
        settings.selectAnalysisModel("gpt-6.2-sol")
        settings.openAIProcessing = .fast
        let sol62Fast = AnalysisPerformance.estimatedRange(settings)
        XCTAssertNotNil(sol62Fast)
        XCTAssertGreaterThan(AnalysisMetricTier.bounds(sol62Fast!.speed)!.lowerBound, 53)
        XCTAssertLessThan(AnalysisMetricTier.bounds(sol62Fast!.ttft)!.upperBound, 2.18)
        settings.openAIProcessing = .ultrafast
        let sol62Ultra = AnalysisPerformance.estimatedRange(settings)
        XCTAssertNotNil(sol62Ultra)
        XCTAssertGreaterThan(AnalysisMetricTier.bounds(sol62Ultra!.speed)!.lowerBound, AnalysisMetricTier.bounds(sol62Fast!.speed)!.lowerBound)
    }

    func testCatalogModelsAndEveryReasoningModeUseCorrectWireParameters() throws {
        let expected: [(ReasoningService, String, [AnalysisThinking])] = [
            (.separateOpenAI, "gpt-6-sol", [.disabled, .low, .medium, .high, .xhigh, .max]),
            (.separateOpenAI, "gpt-6.2-sol", [.low, .medium, .high, .xhigh, .max]),
            (.separateOpenAI, "gpt-6.1-terra", [.disabled, .low, .medium, .high, .xhigh, .max]),
            (.separateOpenAI, "gpt-6-luna", [.disabled, .low, .medium, .high, .xhigh, .max]),
            (.separateOpenAI, "gpt-6.1-sol", [.low, .medium, .high, .xhigh, .max]),
            (.separateOpenAI, "gpt-6-astra", [.low, .medium, .high, .xhigh, .max]),
            (.separateOpenAI, "gpt-6.2-astra", [.low, .medium, .high, .xhigh, .max]),
            (.anthropic, "claude-sonnet-5-5", [.low, .medium, .high, .xhigh]),
            (.anthropic, "claude-haiku-5-5", [.low, .medium, .high, .xhigh]),
            (.anthropic, "claude-opus-5-5", [.low, .medium, .high, .xhigh]),
            (.deepSeek, "deepseek-flash", [.disabled, .low, .high, .max]),
            (.deepSeek, "deepseek-v4-pro", [.disabled, .low, .high, .max]),
            (.qwen, "qwen3.8-flash", [.disabled, .low, .medium, .xhigh]),
            (.qwen, "qwen4-max", [.disabled, .low, .high, .xhigh]),
            (.glm, "glm-5.3-flashx", [.low, .high, .max]),
            (.glm, "glm-5.3-flash", [.low, .high, .max]),
            (.glm, "glm-5.3", [.low, .high, .max]),
            (.kimi, "kimi-k3.1-pro-highspeed", [.low, .high, .max]),
            (.kimi, "kimi-k3.1-pro", [.low, .high, .max]),
            (.kimi, "kimi-k3", [.low, .high, .max]),
            (.kimi, "kimi-k2.6", [.disabled, .enabled]),
            (.gemini, "gemini-3.8-flash", [.low, .medium, .high]),
            (.gemini, "gemini-4-hydrogen", [.low, .medium, .high, .xhigh]),
            (.gemini, "gemini-3.5-flash-lite", [.low, .medium, .high]),
            (.gemini, "gemini-3.1-flash-lite", [.low, .medium, .high]),
            (.gemini, "gemini-4-neon", [.low, .medium, .high, .xhigh]),
            (.volcengine, "doubao-seed-2-1-turbo-260628", [.modelDefault]),
            (.volcengine, "doubao-seed-2-1-lite-260915", [.modelDefault]),
            (.volcengine, "doubao-seed-2-1-pro-260915", [.modelDefault]),
            (.volcengine, "doubao-seed-evolving", [.modelDefault]),
            (.openRouter, "google/gemini-3.1-flash-lite", [.modelDefault]),
            (.openRouter, "openai/gpt-6-sol", [.modelDefault]),
            (.openRouter, "anthropic/claude-sonnet-5.5", [.modelDefault]),
            (.openRouter, "deepseek/deepseek-v4.1-flash", [.modelDefault]),
            (.groq, "openai/gpt-oss-120b", [.low, .medium, .high]),
            (.groq, "qwen/qwen3.8-27b", [.modelDefault]),
            (.groq, "llama-3.3-70b-versatile", [.modelDefault]),
            (.groq, "openai/gpt-oss-20b", [.low, .medium, .high]),
            (.cerebras, "gpt-oss-120b", [.low, .medium, .high]),
            (.cerebras, "qwen-3.8-27b", [.modelDefault]),
            (.cerebras, "llama-3.3-70b", [.modelDefault]),
            (.siliconFlow, "deepseek-ai/DeepSeek-V4.1-Flash", [.modelDefault]),
            (.siliconFlow, "zai-org/GLM-5.3-Flash", [.modelDefault]),
            (.siliconFlow, "Qwen/Qwen3.8-27B", [.modelDefault]),
            (.siliconFlow, "Qwen/Qwen3.6-35B-A3B", [.modelDefault]),
            (.siliconFlow, "tencent/Hy4-preview", [.modelDefault]),
            (.siliconFlow, "meituan-longcat/LongCat-2.0", [.modelDefault]),
            (.siliconFlow, "deepseek-ai/DeepSeek-V3.2", [.modelDefault]),
            (.siliconFlow, "zai-org/GLM-5.3", [.modelDefault]),
            (.siliconFlow, "deepseek-ai/DeepSeek-V4-Pro", [.modelDefault]),
            (.siliconFlow, "Pro/moonshotai/Kimi-K2.6", [.modelDefault]),
            (.ollama, "qwen3:8b", [.modelDefault]),
            (.ollama, "llama3.2:latest", [.modelDefault]),
            (.ollama, "deepseek-r1:8b", [.modelDefault])
        ]
        XCTAssertEqual(AnalysisModelCatalog.models.count, expected.count)
        let answer = AnswerRequest(query: .formulate(question: "A synthetic test?", context: ""), conversation: "", scenario: .interview, sources: [])
        for (service, model, modes) in expected {
            var settings = AppSettings(); settings.selectAnalysisService(service); settings.selectAnalysisModel(model)
            XCTAssertEqual(service.availableThinkingModes(for: model), modes)
            let credential = try settings.analysisCredentialReference()
            for mode in modes {
                settings.analysisThinking = mode
                let provider = try ReasoningProviderFactory.make(settings: settings, liveKey: "must-not-use", analysisKey: "fixture")
                let http: URLRequest
                if let openai = provider as? OpenAIReasoningProvider { http = try openai.httpRequest(answer) }
                else if let anthropic = provider as? AnthropicMessagesProvider { http = try anthropic.httpRequest(answer) }
                else { http = try XCTUnwrap(provider as? ChatCompletionsProvider).httpRequest(answer) }
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: http.httpBody!) as? [String: Any])
                XCTAssertEqual(body["model"] as? String, model)
                XCTAssertEqual(body["stream"] as? Bool, true)
                XCTAssertEqual(http.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                XCTAssertEqual(try settings.analysisCredentialReference(), credential)
                XCTAssertNil(body["thinking_budget"])
                XCTAssertEqual(body["service_tier"] as? String, service == .separateOpenAI ? "fast" : nil)
                if service == .separateOpenAI {
                    XCTAssertEqual((body["reasoning"] as? [String: String])?["effort"], mode.referenceKey)
                    XCTAssertNil(body["thinking"]); XCTAssertNil(body["reasoning_effort"])
                    XCTAssertTrue((body["input"] as? String)?.contains("synthetic") == true)
                } else if service == .anthropic {
                    XCTAssertEqual(http.url?.absoluteString, "https://api.anthropic.com/v1/messages")
                    XCTAssertEqual(http.value(forHTTPHeaderField: "anthropic-version"), AnthropicMessagesProvider.apiVersion)
                    XCTAssertEqual((body["thinking"] as? [String: String])?["type"], "adaptive")
                    XCTAssertEqual((body["output_config"] as? [String: String])?["effort"], mode.effort)
                    XCTAssertNil(body["temperature"]); XCTAssertNil(body["top_p"]); XCTAssertNil(body["top_k"])
                    XCTAssertNil(body["reasoning"]); XCTAssertNil(body["reasoning_effort"])
                } else {
                    XCTAssertNil(body["reasoning"])
                    XCTAssertEqual(body["reasoning_effort"] as? String, mode.effort)
                    if service == .qwen {
                        XCTAssertEqual(body["enable_thinking"] as? Bool, mode != .disabled)
                        XCTAssertNil(body["thinking"])
                    } else if ["kimi-k3", "kimi-k3.1-pro", "kimi-k3.1-pro-highspeed"].contains(model) ||
                                [.gemini, .openRouter, .groq, .cerebras, .volcengine, .siliconFlow, .ollama].contains(service) {
                        XCTAssertNil(body["thinking"], "\(model) must not receive legacy thinking toggle")
                        XCTAssertNil(body["enable_thinking"])
                    } else {
                        XCTAssertEqual((body["thinking"] as? [String: String])?["type"], mode == .disabled ? "disabled" : "enabled")
                        XCTAssertNil(body["enable_thinking"])
                    }
                }
            }
        }
    }

    func testUnknownModelAndLegacyIllegalEffortCannotLeakReasoningParameters() throws {
        let answer = AnswerRequest(query: .formulate(question: "fixture", context: ""), conversation: "", scenario: .interview, sources: [])
        for service in ReasoningService.allCases {
            var settings = AppSettings(); settings.selectAnalysisService(service); settings.selectAnalysisModel("new-user-deployment")
            settings.reasoningEffort = "max"; settings.deepSeekEffort = "max"
            settings.presetConnection?.thinking = .max
            if service == .compatible { settings.compatibleBaseURL = "https://fixture.example/v1" }
            XCTAssertEqual(settings.analysisThinking, .modelDefault)
            XCTAssertEqual(service.availableThinkingModes(for: settings.analysisModel), [.modelDefault])
            let provider = try ReasoningProviderFactory.make(settings: settings, liveKey: "fixture", analysisKey: "fixture")
            let http: URLRequest
            if let p = provider as? OpenAIReasoningProvider { http = try p.httpRequest(answer) }
            else if let p = provider as? AnthropicMessagesProvider { http = try p.httpRequest(answer) }
            else { http = try XCTUnwrap(provider as? ChatCompletionsProvider).httpRequest(answer) }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: http.httpBody!) as? [String: Any])
            for field in ["reasoning", "reasoning_effort", "thinking", "enable_thinking", "output_config"] { XCTAssertNil(body[field], "\(service) \(field)") }
        }
        XCTAssertEqual(AnalysisModelCatalog.normalized("none", model: "gpt-6.1-sol", service: .separateOpenAI), .low)
        XCTAssertEqual(AnalysisModelCatalog.normalized("low", model: "kimi-k2.6", service: .kimi), .enabled)
        XCTAssertEqual(AnalysisModelCatalog.normalized("high", model: "qwen3.8-flash", service: .qwen), .xhigh)
        XCTAssertEqual(AnalysisModelCatalog.normalized("medium", model: "deepseek-flash", service: .deepSeek), .high)
    }

    func testFiveRecommendationsRestoreSavedChoicesAndKeepEndpointKeys() throws {
        let expected: [(ReasoningService, String, AnalysisThinking)] = [
            (.separateOpenAI, "gpt-6-sol", .disabled), (.deepSeek, "deepseek-flash", .disabled),
            (.qwen, "qwen3.8-flash", .disabled), (.glm, "glm-5.3-flashx", .low), (.kimi, "kimi-k3.1-pro-highspeed", .low)
        ]
        var settings = AppSettings()
        for (service, model, mode) in expected {
            settings.selectAnalysisService(service)
            XCTAssertEqual(settings.analysisModel, model); XCTAssertEqual(settings.analysisThinking, mode)
            XCTAssertTrue(settings.usesRecommendedAnalysis)
            settings.analysisThinking = service == .kimi ? .disabled : service == .qwen ? .xhigh : .max
            let chosen = settings.analysisThinking
            let key = try settings.analysisCredentialReference()
            settings.selectAnalysisService(.compatible); settings.selectAnalysisService(service)
            XCTAssertEqual(settings.analysisThinking, chosen)
            let saved = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
            XCTAssertEqual(saved, settings)
            settings.selectAnalysisModel("manual-id")
            XCTAssertFalse(settings.usesRecommendedAnalysis)
            settings.applyAnalysisRecommendation()
            XCTAssertEqual(settings.analysisModel, model); XCTAssertEqual(settings.analysisThinking, mode)
            XCTAssertEqual(try settings.analysisCredentialReference(), key)
            if service.isPreset {
                settings.presetConnection?.baseURL = "https://test-region.example/v1"
                let scopedKey = try settings.analysisCredentialReference()
                settings.applyAnalysisRecommendation()
                XCTAssertEqual(try settings.analysisCredentialReference(), scopedKey)
            }
        }
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"glmConnection":{"baseURL":"https://open.bigmodel.cn/api/paas/v4","model":"glm-5.3-flash","thinking":"max"},"kimiConnection":{"baseURL":"https://api.moonshot.cn/v1","model":"kimi-k2.6","thinking":"disabled"}}"#.utf8))
        XCTAssertEqual(legacy.glmConnection.model, "glm-5.3-flash"); XCTAssertEqual(legacy.glmConnection.thinking, .max)
        XCTAssertEqual(legacy.kimiConnection.thinking, .disabled, "New-install recommendations must not overwrite existing accounts")
    }

    func testOfficialPricesConvertAmountsAndStayScopedToRegions() throws {
        var settings = AppSettings(); settings.language = .english; settings.selectAnalysisModel("gpt-6-luna"); settings.openAIProcessing = .standard
        let usd = try XCTUnwrap(AnalysisPricing.display(settings))
        XCTAssertEqual(usd.input, 0.10); XCTAssertEqual(usd.output, 0.50); XCTAssertNil(usd.exchangeRate)
        settings.language = .simplifiedChinese
        let cny = try XCTUnwrap(AnalysisPricing.display(settings))
        XCTAssertEqual(cny.input, 0.10 * 7.4992 / 1.1206, accuracy: 0.0000001)
        XCTAssertEqual(cny.output, 0.50 * 7.4992 / 1.1206, accuracy: 0.0000001)
        XCTAssertTrue(cny.summary(.simplifiedChinese).contains("¥0.67"))
        XCTAssertEqual(cny.exchangeRate?.date, "2026-10-09")
        settings.selectAnalysisService(.glm)
        let glm = try XCTUnwrap(AnalysisPricing.display(settings))
        XCTAssertEqual(glm.input, 2); XCTAssertEqual(glm.output, 7); XCTAssertNil(glm.exchangeRate)
        settings.language = .english
        XCTAssertEqual(try XCTUnwrap(AnalysisPricing.display(settings)).input, 2 / (7.4992 / 1.1206), accuracy: 0.000001)
        settings.glmConnection.baseURL = "https://api.z.ai/api/paas/v4"
        let glmIntl = try XCTUnwrap(AnalysisPricing.display(settings))
        XCTAssertEqual(glmIntl.quote.currency, .usd)
        XCTAssertEqual(glmIntl.quote.input, 0.37)
        XCTAssertEqual(glmIntl.quote.output, 1.25)
        settings.selectAnalysisService(.qwen)
        settings.language = .simplifiedChinese
        XCTAssertEqual(AnalysisPricing.display(settings)?.input, 0.8)
        settings.qwenConnection.baseURL = "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
        let qwenIntl = try XCTUnwrap(AnalysisPricing.display(settings))
        XCTAssertEqual(qwenIntl.quote.currency, .usd)
        XCTAssertEqual(qwenIntl.quote.input, 0.15)
        XCTAssertEqual(qwenIntl.quote.output, 0.47)
        settings.qwenConnection.baseURL = "https://proxy.example/v1"
        XCTAssertNil(AnalysisPricing.display(settings)); XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample)
        settings.selectAnalysisService(.compatible); settings.compatibleModel = "gpt-6-luna"
        XCTAssertNil(AnalysisPricing.display(settings))
        for quote in AnalysisPricing.quotes {
            XCTAssertEqual(quote.unit, 1_000_000); XCTAssertGreaterThan(quote.input, 0); XCTAssertGreaterThan(quote.output, 0)
            XCTAssertTrue(["2026-10-11", "2026-11-28", "2026-11-29"].contains(quote.checkedAt), "Unexpected checkedAt \(quote.checkedAt)")
            XCTAssertTrue(quote.sourceURL.hasPrefix("https://"))
        }
    }

    func testAllProductSpecifiedReferenceRowsAreExactAndMissingEffortsStayEmpty() {
        let rows: [(String, String, Double, Double)] = [
            ("gpt-6-luna", "none", 0.83, 117.5), ("gpt-6-luna", "low", 3.07, 133),
            ("gpt-6-sol", "none", 0.93, 97.2), ("gpt-6-sol", "low", 1.70, 104.4),
            ("gpt-6.1-sol", "low", 3.04, 51.3), ("deepseek-flash", "none", 1.15, 222.1),
            ("deepseek-flash", "low", 1.13, 153), ("qwen3.8-flash", "none", 1.50, 55),
            ("qwen3.8-flash", "low", 2, 55), ("glm-5.3-flash", "low", 2.35, 95),
            ("glm-5.3-flashx", "low", 1.52, 284), ("kimi-k2.6", "none", 2.74, 59),
            ("kimi-k2.6", "enabled", 2.75, 57), ("kimi-k3", "low", 3.95, 26)
        ]
        for (model, effort, ttft, speed) in rows {
            let sample = AnalysisPerformance.samples.first { $0.model == model && $0.effort == effort }
            XCTAssertEqual(sample?.firstTokenSeconds, ttft); XCTAssertEqual(sample?.tokensPerSecond, speed)
            if model.hasPrefix("qwen") || model.hasPrefix("glm") { XCTAssertTrue(sample?.productReference == true) }
        }
        var settings = AppSettings(); settings.selectAnalysisModel("gpt-6-luna"); settings.analysisThinking = .medium
        XCTAssertNil(AnalysisPerformance.selection(settings).sample)
        settings.selectAnalysisService(.glm); settings.analysisThinking = .high
        XCTAssertNil(AnalysisPerformance.selection(settings).sample, "FlashX must not borrow Flash high")
        settings.selectAnalysisService(.kimi); settings.selectAnalysisModel("kimi-k2.6"); settings.analysisThinking = .enabled
        XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.firstAnswerSeconds, 80.95)
        XCTAssertNotEqual(AnalysisPerformance.selection(settings).matchingSample?.firstTokenSeconds, 80.95)
    }

    func testErrorBodiesOnlyExposeSafeCategories() throws {
        let privateBody = Data(#"{"error":{"code":"model_not_found","message":"private-key-and-meeting-content"}}"#.utf8)
        XCTAssertThrowsError(try OpenAIHTTP.check(400, data: privateBody)) { error in
            XCTAssertEqual(OnboardingConnectionFailure.classify(error), .model)
            XCTAssertFalse(error.localizedDescription.contains("private"))
        }
        let unsupported = Data(#"{"error":{"code":"unsupported_parameter","message":"private"}}"#.utf8)
        XCTAssertThrowsError(try OpenAIHTTP.check(400, data: unsupported)) { error in
            XCTAssertEqual(OnboardingConnectionFailure.classify(error), .parameters)
        }
    }
}

private final class BlurNumberPreviewValues: ObservableObject {
    @Published var number = "3.07"
}
private struct BlurNumberPreview: View {
    @ObservedObject var values: BlurNumberPreviewValues
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("参考首 Token 延迟").font(.system(size: 12)).foregroundStyle(.secondary)
            StaggeredBlurNumber(values.number, prefix: "≈ ", suffix: " s", size: 28)
            HStack(spacing: 12) {
                ForEach([OnboardingCapabilityStatus.ready, .installed, .download, .verifying].indices, id: \.self) { index in
                    OnboardingCapabilityBadge(status: [OnboardingCapabilityStatus.ready, .installed, .download, .verifying][index], language: .simplifiedChinese)
                }
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color.white).preferredColorScheme(.light)
    }
}

extension AnalysisSelectionTests {
    func testAll58ConfigurationsRoundTripAndBuildMatchingRequests() throws {
        let rows = AnalysisConfigurations.all
        XCTAssertEqual(rows.count, 58)
        XCTAssertEqual(Set(rows.map { "\($0.model)|\($0.thinking)|\($0.processing)" }).count, 58)
        XCTAssertEqual(rows.filter { $0.kind == .estimate }.count, 27)
        XCTAssertEqual(rows.filter { $0.kind == .community }.count, 4)
        XCTAssertEqual(rows.filter { $0.kind == .publicSnapshot }.count, 27)
        let answer = AnswerRequest(query: .formulate(question: "Synthetic fixture", context: ""), conversation: "", scenario: .interview, sources: [])
        for row in rows {
            var settings = AppSettings()
            settings.selectAnalysisService(row.service); settings.selectAnalysisModel(row.model)
            settings.analysisThinking = row.thinking; settings.analysisProcessing = row.processing
            settings.language = row.currency == "USD" ? .english : .simplifiedChinese
            XCTAssertEqual(AnalysisConfigurations.selection(settings)?.id, row.id, row.label)
            XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)), settings)
            let provider = try ReasoningProviderFactory.make(settings: settings, liveKey: nil, analysisKey: "test-only")
            let request: URLRequest
            if let p = provider as? OpenAIReasoningProvider { request = try p.httpRequest(answer) }
            else { request = try XCTUnwrap(provider as? ChatCompletionsProvider).httpRequest(answer) }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
            XCTAssertEqual(body["model"] as? String, row.model)
            XCTAssertEqual(body["service_tier"] as? String, settings.isOpenAIAnalysis ? row.processing.wireValue : nil)
            if settings.isOpenAIAnalysis { XCTAssertEqual((body["reasoning"] as? [String: String])?["effort"], row.thinking.referenceKey) }
            else { XCTAssertEqual(body["reasoning_effort"] as? String, row.thinking.effort) }
            let price = try XCTUnwrap(AnalysisPricing.display(settings), row.label)
            XCTAssertGreaterThan(price.input, 0, row.label); XCTAssertGreaterThan(price.output, 0, row.label)
            if row.kind == .estimate {
                XCTAssertNil(row.firstTokenSeconds); XCTAssertNil(row.tokensPerSecond)
                XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample, "An estimate is not a measurement")
                XCTAssertFalse(row.ttft.isEmpty); XCTAssertFalse(row.speed.isEmpty)
            } else {
                XCTAssertNotNil(row.firstTokenSeconds); XCTAssertNotNil(row.tokensPerSecond)
            }
        }
    }

    func testRecommendedMenuPartitionsAndTopFiveFollowSourceTable() {
        XCTAssertEqual(AnalysisConfigurations.topFive.map(\.rank), [1, 2, 3, 4, 5])
        XCTAssertEqual(AnalysisConfigurations.topFive.map(\.model), ["gpt-6-sol", "deepseek-flash", "gpt-6-luna", "gpt-6-sol", "glm-5.3-flashx"])
        XCTAssertEqual(AnalysisConfigurations.all.filter(\.providerDefault).count, 5)
        for row in AnalysisConfigurations.all {
            XCTAssertTrue(AnalysisConfigurations.processingModes(model: row.model).contains(row.processing))
        }
        XCTAssertTrue(AnalysisConfigurations.modelIsRecommended("kimi-k3.1-pro-highspeed"))
        XCTAssertTrue(AnalysisConfigurations.modelIsRecommended("kimi-k3.1-pro"))
        XCTAssertTrue(AnalysisConfigurations.modelIsRecommended("kimi-k3"))
        XCTAssertTrue(AnalysisConfigurations.modelIsRecommended("kimi-k2.6"))
        XCTAssertFalse(AnalysisConfigurations.modelIsRecommended("gpt-6.1-sol"))
        XCTAssertTrue(AnalysisConfigurations.modelIsRecommended("gpt-6.2-sol"))
        XCTAssertTrue(AnalysisConfigurations.modelIsRecommended("gpt-6.1-terra"))
        XCTAssertTrue(AnalysisConfigurations.modelIsRecommended("glm-5.3"))
        XCTAssertTrue(AnalysisConfigurations.modelIsRecommended("deepseek-v4-pro"))
        XCTAssertFalse(AnalysisConfigurations.recommended(model: "gpt-6-sol", thinking: .medium, processing: .standard))
        XCTAssertTrue(AnalysisConfigurations.recommended(model: "gpt-6-luna", thinking: .disabled, processing: .fast))
        XCTAssertTrue(AnalysisConfigurations.all.filter { $0.processing == .ultrafast }.allSatisfy { !$0.recommended })
    }

    func testExplicitCredentialCheckHasUsefulFeedbackForEveryReadOutcome() {
        let missing = CredentialState()
        let found = CredentialState(key: "private-fixture-must-not-appear")
        let authorization = CredentialState(needsAuthorization: true)
        for (state, result) in [(missing, CredentialCheckFeedback.missing), (found, .found), (authorization, .authorization)] {
            let feedback = CredentialCheckFeedback.resolve(checking: false, available: state.key != nil, authorization: state.needsAuthorization, status: state.message)
            XCTAssertEqual(feedback, result)
            for language in [AppLanguage.english, .simplifiedChinese] {
                XCTAssertFalse(feedback.message(language).isEmpty)
                XCTAssertFalse(feedback.message(language).contains("private-fixture"))
            }
        }
        XCTAssertEqual(CredentialCheckFeedback.resolve(checking: true, available: false, authorization: false, status: missing.message), .checking)
        XCTAssertEqual(CredentialCheckFeedback.resolve(checking: false, available: false, authorization: false, status: "Keychain read failed (-50)"), .failed)
        XCTAssertTrue(CredentialCheckFeedback.found.message(.simplifiedChinese).contains("未发送 API 请求"))
        XCTAssertTrue(CredentialCheckFeedback.missing.message(.simplifiedChinese).contains("上方输入并保存"))
    }
}

extension AnalysisSelectionTests {
    @MainActor func testManualCredentialReadsKeepFormStableAndPublishDurableResults() async throws {
        for expected in [CredentialCheckFeedback.found, .missing, .authorization, .failed] {
            let suite = "LiveCopilot-KeyCheck-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let app = AppCoordinator(mock: true, emitMockConversation: false, mockDefaults: defaults,
                                     mockKnowledgeDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
                                     credentialReader: { _, interactive in
                guard interactive else { return CredentialState() }
                try await Task.sleep(for: .milliseconds(30))
                switch expected {
                case .found: return CredentialState(key: "fixture-never-displayed")
                case .missing: return CredentialState()
                case .authorization: return CredentialState(needsAuthorization: true)
                default: throw CopilotError.message("Synthetic keychain read failure")
                }
            })
            app.settings.selectAnalysisService(.separateOpenAI)
            await app.refreshAnalysisKeyState()?.value
            for analysis in [true, false] {
                if analysis { app.hasAnalysisKey = true } else { app.hasAPIKey = true }
                let read = analysis ? app.refreshAnalysisKeyState(interactive: true) : app.refreshKeyState(interactive: true)
                XCTAssertEqual(analysis ? app.analysisKeyCheckFeedback : app.liveKeyCheckFeedback, .checking)
                XCTAssertTrue(analysis ? app.hasAnalysisKey : app.hasAPIKey, "Starting a read must not remove and reinsert the form")
                await read?.value
                XCTAssertEqual(analysis ? app.analysisKeyCheckFeedback : app.liveKeyCheckFeedback, expected)
                XCTAssertFalse(analysis ? app.isCheckingAnalysisKey : app.isCheckingKey)
                XCTAssertEqual(analysis ? app.hasAnalysisKey : app.hasAPIKey, expected == .found)
                app.settings.language = .english
                XCTAssertEqual(analysis ? app.analysisKeyCheckFeedback : app.liveKeyCheckFeedback, expected, "Ordinary view updates must not discard a completed check")
                XCTAssertFalse(expected.message(.english).contains("fixture-never-displayed"))
            }
            await app.shutdown(); defaults.removePersistentDomain(forName: suite)
        }
    }

    @MainActor func testCredentialCheckCannotPublishOldProviderResultAfterSwitching() async throws {
        let suite = "LiveCopilot-KeyCheck-Switch-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let app = AppCoordinator(mock: true, emitMockConversation: false, mockDefaults: defaults,
                                 mockKnowledgeDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
                                 credentialReader: { _, interactive in
            if interactive { try await Task.sleep(for: .milliseconds(40)); return CredentialState(key: "old-provider") }
            return CredentialState()
        })
        await app.refreshAnalysisKeyState()?.value
        let old = app.refreshAnalysisKeyState(interactive: true)
        app.settings.selectAnalysisService(.deepSeek)
        await old?.value
        XCTAssertNil(app.analysisKeyCheckFeedback)
        XCTAssertFalse(app.hasAnalysisKey)
        XCTAssertEqual(app.settings.reasoningService, .deepSeek)
        await app.shutdown(); defaults.removePersistentDomain(forName: suite)
    }

    func testV214NewModelsCapabilitiesPricingAndRouteMatching() throws {
        // 1. Qwen4 Max keeps .high instead of rewriting to .xhigh like Qwen3.8 Flash.
        XCTAssertEqual(AnalysisModelCatalog.normalized(.high, model: "qwen4-max", service: .qwen), .high)
        XCTAssertEqual(AnalysisModelCatalog.normalized(.high, model: "qwen3.8-flash", service: .qwen), .xhigh)
        XCTAssertEqual(AnalysisModelCatalog.normalized(.max, model: "qwen4-max", service: .qwen), .xhigh)

        // 2. DeepSeek displays both off-peak and peak rates, and display name includes 1017.
        XCTAssertEqual(AnalysisModelCatalog.model("deepseek-flash", service: .deepSeek)?.name, "DeepSeek V4.1 Flash 1017")
        var settings = AppSettings()
        settings.selectAnalysisService(.deepSeek)
        settings.language = .simplifiedChinese
        let dsCNY = try XCTUnwrap(AnalysisPricing.display(settings))
        XCTAssertEqual(dsCNY.quote.currency, .cny)
        XCTAssertEqual(dsCNY.input, 1); XCTAssertEqual(dsCNY.output, 4)
        XCTAssertEqual(dsCNY.peakInput, 2); XCTAssertEqual(dsCNY.peakOutput, 8)
        XCTAssertTrue(dsCNY.summary(.simplifiedChinese).contains("低峰"))
        XCTAssertTrue(dsCNY.summary(.simplifiedChinese).contains("高峰"))
        settings.language = .english
        let dsUSD = try XCTUnwrap(AnalysisPricing.display(settings))
        XCTAssertEqual(dsUSD.quote.currency, .usd)
        XCTAssertEqual(dsUSD.input, 0.15); XCTAssertEqual(dsUSD.output, 0.60)
        XCTAssertEqual(dsUSD.peakInput, 0.30); XCTAssertEqual(dsUSD.peakOutput, 1.20)

        // 3. New OpenAI models support Fast pricing, AA v3 Standard snapshots, and nil Fast performance.
        settings.selectAnalysisService(.separateOpenAI); settings.language = .english
        settings.selectAnalysisModel("gpt-6.2-sol")
        settings.analysisProcessing = .standard
        XCTAssertEqual(settings.analysisThinking, .low)
        XCTAssertTrue(settings.supportsOpenAIFast)
        XCTAssertEqual(AnalysisPricing.display(settings)?.input, 2)
        XCTAssertEqual(AnalysisPricing.display(settings)?.output, 10)
        let sol62Sample = try XCTUnwrap(AnalysisPerformance.selection(settings).matchingSample)
        XCTAssertEqual(sol62Sample.firstTokenSeconds, 2.18)
        XCTAssertEqual(sol62Sample.tokensPerSecond, 53)
        XCTAssertEqual(sol62Sample.sourceKind, .aaV3Snapshot)
        settings.analysisProcessing = .fast
        XCTAssertEqual(AnalysisPricing.display(settings)?.input, 4)
        XCTAssertEqual(AnalysisPricing.display(settings)?.output, 20)
        XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample, "Fast tier must not borrow Standard snapshot")

        settings.selectAnalysisModel("gpt-6.1-terra")
        settings.analysisProcessing = .standard
        XCTAssertEqual(settings.analysisThinking, .disabled)
        XCTAssertTrue(settings.supportsOpenAIFast)
        XCTAssertEqual(AnalysisPricing.display(settings)?.input, 1)
        XCTAssertEqual(AnalysisPricing.display(settings)?.output, 5)
        XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.firstTokenSeconds, 2.53)
        settings.analysisProcessing = .fast
        XCTAssertEqual(AnalysisPricing.display(settings)?.input, 2)
        XCTAssertEqual(AnalysisPricing.display(settings)?.output, 10)

        // 4. Performance strictly requires route match: international routes must not borrow China snapshots.
        settings.selectAnalysisService(.qwen)
        settings.selectAnalysisModel("qwen3.8-flash")
        settings.qwenConnection.baseURL = "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
        XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample, "qwen-intl must not borrow qwen-cn snapshot")
        XCTAssertNil(AnalysisConfigurations.selection(settings), "qwen-intl must not match qwen-cn configuration row")
        XCTAssertNotNil(AnalysisPricing.display(settings), "qwen-intl still has verified USD price")

        // 5. Qwen4 Max Off has OpenRouter public p50 snapshot and verified CNY price; Low is discouraged for real-time.
        settings.qwenConnection.baseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"
        settings.selectAnalysisModel("qwen4-max")
        settings.language = .simplifiedChinese
        XCTAssertEqual(settings.analysisThinking, .disabled)
        XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.firstTokenSeconds, 1.78)
        XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.tokensPerSecond, 69)
        XCTAssertFalse(AnalysisPerformance.isDiscouragedForRealTime(settings))
        settings.analysisThinking = .low
        XCTAssertTrue(AnalysisPerformance.isDiscouragedForRealTime(settings))
        XCTAssertEqual(AnalysisPricing.display(settings)?.input, 10)
        XCTAssertEqual(AnalysisPricing.display(settings)?.output, 30)

        // 6. Kimi K2.6 deprecation notice & K3.1 Pro pricing (CN and Intl).
        settings.selectAnalysisService(.kimi)
        XCTAssertNotNil(AnalysisModelCatalog.model("kimi-k2.6", service: .kimi)?.deprecationNotice(.simplifiedChinese))
        XCTAssertNil(AnalysisModelCatalog.model("kimi-k3.1-pro", service: .kimi)?.deprecationNotice(.simplifiedChinese))
        settings.selectAnalysisModel("kimi-k3.1-pro")
        XCTAssertEqual(AnalysisPricing.display(settings)?.input, 13)
        XCTAssertEqual(AnalysisPricing.display(settings)?.output, 68)
        XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample)
        settings.kimiConnection.baseURL = "https://api.moonshot.ai/v1"
        settings.language = .english
        XCTAssertEqual(AnalysisPricing.display(settings)?.input, 2)
        XCTAssertEqual(AnalysisPricing.display(settings)?.output, 10)

        // 7. FeaturedAnalysisConfiguration.title uses actual thinking mode, not hardcoded Low.
        let offFeatured = FeaturedAnalysisConfiguration(
            service: .separateOpenAI, model: "gpt-6.1-terra", name: "GPT-6.1 Terra",
            thinking: .disabled, processing: .standard, english: "en", chinese: "zh")
        XCTAssertEqual(offFeatured.title, "GPT-6.1 Terra · Off · Standard")
    }

    func testSavedLegacySettingsDecodeAndPreserveModelsEffortsAndEndpoints() throws {
        let payload = """
        {
          "reasoningService": "kimi",
          "reasoningModel": "gpt-6-sol",
          "reasoningEffort": "high",
          "openAIProcessing": "fast",
          "deepSeekModel": "deepseek-flash",
          "deepSeekEffort": "low",
          "qwenConnection": {"baseURL": "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", "model": "qwen3.8-flash", "thinking": "xhigh"},
          "glmConnection": {"baseURL": "https://api.z.ai/api/paas/v4", "model": "glm-5.3-flash", "thinking": "max"},
          "kimiConnection": {"baseURL": "https://api.moonshot.cn/v1", "model": "kimi-k2.6", "thinking": "disabled"},
          "compatibleBaseURL": "https://openrouter.ai/api/v1",
          "compatiblePath": "chat/completions",
          "compatibleModel": "custom/my-model"
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(payload.utf8))
        XCTAssertEqual(decoded.reasoningService, .kimi)
        XCTAssertEqual(decoded.reasoningModel, "gpt-6-sol")
        XCTAssertEqual(decoded.reasoningEffort, "high")
        XCTAssertEqual(decoded.openAIProcessing, .fast)
        XCTAssertEqual(decoded.deepSeekModel, "deepseek-flash")
        XCTAssertEqual(decoded.deepSeekEffort, "low")
        XCTAssertEqual(decoded.qwenConnection.baseURL, "https://dashscope-intl.aliyuncs.com/compatible-mode/v1")
        XCTAssertEqual(decoded.qwenConnection.model, "qwen3.8-flash")
        XCTAssertEqual(decoded.qwenConnection.thinking, .xhigh)
        XCTAssertEqual(decoded.glmConnection.baseURL, "https://api.z.ai/api/paas/v4")
        XCTAssertEqual(decoded.glmConnection.model, "glm-5.3-flash")
        XCTAssertEqual(decoded.glmConnection.thinking, .max)
        XCTAssertEqual(decoded.kimiConnection.baseURL, "https://api.moonshot.cn/v1")
        XCTAssertEqual(decoded.kimiConnection.model, "kimi-k2.6")
        XCTAssertEqual(decoded.kimiConnection.thinking, .disabled)
        XCTAssertEqual(decoded.compatibleBaseURL, "https://openrouter.ai/api/v1")
        XCTAssertEqual(decoded.compatibleModel, "custom/my-model")
        XCTAssertEqual(decoded.anthropicModel, "claude-sonnet-5-5")
        XCTAssertEqual(decoded.anthropicEffort, "low")
    }

    func testAnthropicRequestMappingCredentialsAndLaunchCatalog() throws {
        var settings = AppSettings()
        settings.selectRecommendedAnalysisService(.anthropic)
        XCTAssertEqual(settings.analysisModel, "claude-sonnet-5-5")
        XCTAssertEqual(settings.analysisThinking, .low)
        XCTAssertTrue(settings.usesRecommendedAnalysis)
        XCTAssertTrue(AnalysisConfigurations.modelIsRecommended("claude-sonnet-5-5"))
        XCTAssertTrue(AnalysisConfigurations.modelIsRecommended("claude-haiku-5-5"))
        XCTAssertFalse(AnalysisConfigurations.modelIsRecommended("claude-opus-5-5"))
        XCTAssertEqual(AnalysisPricing.display(settings)?.input, 2)
        XCTAssertEqual(AnalysisPricing.display(settings)?.output, 10)
        XCTAssertEqual(AnalysisPerformance.selection(settings).matchingSample?.firstTokenSeconds, 3.55)

        // Independent Keychain CredentialReference and no Live key inheritance.
        let anthropicRef = try settings.analysisCredentialReference()
        XCTAssertEqual(anthropicRef, .anthropic)
        XCTAssertNotEqual(anthropicRef, .live)
        XCTAssertNotEqual(anthropicRef, .separateOpenAI)
        XCTAssertNotEqual(anthropicRef, .deepSeek)
        XCTAssertThrowsError(try ReasoningProviderFactory.make(settings: settings, liveKey: "openai-live-only", analysisKey: nil))

        // Request body mapping: instructions -> system, input -> user message, adaptive thinking + effort, no sampling params.
        let provider = try XCTUnwrap(ReasoningProviderFactory.make(settings: settings, liveKey: "never-use", analysisKey: "claude-fixture-key") as? AnthropicMessagesProvider)
        let answer = AnswerRequest(query: .formulate(question: "Explain B-trees.", context: ""), conversation: "", scenario: .interview, sources: [])
        let http = try provider.httpRequest(answer)
        XCTAssertEqual(http.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(http.httpMethod, "POST")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Authorization"), "Bearer claude-fixture-key")
        XCTAssertEqual(http.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(http.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-sonnet-5-5")
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["max_tokens"] as? Int, 4096)
        XCTAssertEqual(body["system"] as? String, answer.instructions)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["role"], "user")
        XCTAssertEqual(messages[0]["content"], answer.input)
        XCTAssertEqual((body["thinking"] as? [String: String])?["type"], "adaptive")
        XCTAssertEqual((body["output_config"] as? [String: String])?["effort"], "low")
        XCTAssertNil(body["temperature"]); XCTAssertNil(body["top_p"]); XCTAssertNil(body["top_k"])
    }

    func testAnthropicSSEStreamingTruncationErrorsAndCancellation() async throws {
        // 1. Happy path: message_start, thinking block + delta (hidden), empty text_delta ignored,
        //    ping & unknown events ignored, text_delta streamed, end_turn + message_stop succeeds.
        let okLines = [
            "event: message_start",
            #"data: {"type":"message_start","message":{"id":"msg_01","type":"message","role":"assistant","content":[],"model":"claude-sonnet-5-5"}}"#,
            "",
            "event: ping",
            #"data: {"type":"ping"}"#,
            "",
            "event: content_block_start",
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            "",
            "event: content_block_delta",
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hidden chain"}}"#,
            "",
            "event: content_block_stop",
            #"data: {"type":"content_block_stop","index":0}"#,
            "",
            "event: future_unknown_event",
            #"data: {"type":"future_unknown_event","foo":"bar"}"#,
            "",
            "event: content_block_delta",
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":""}}"#,
            "",
            "event: content_block_delta",
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hello "}}"#,
            "",
            "event: content_block_delta",
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Claude!"}}"#,
            "",
            "event: message_delta",
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":12}}"#,
            "",
            "event: message_stop",
            #"data: {"type":"message_stop"}"#,
            ""
        ]
        let stageRecorder = StageRecorder()
        var request = AnswerRequest(query: .formulate(question: "Say hello", context: ""), conversation: "", scenario: .interview, sources: [])
        request.onStreamProgress = { stage, _ in await stageRecorder.record(stage) }
        let okProvider = AnthropicMessagesProvider(key: "fixture", model: "claude-sonnet-5-5", effort: "low", transport: ScriptedSSETransport(lines: okLines))
        var collected = ""
        for try await delta in okProvider.stream(request) { collected += delta }
        XCTAssertEqual(collected, "Hello Claude!")
        let stages = await stageRecorder.stages
        XCTAssertEqual(stages, [.firstServiceEvent, .reasoningStarted])
        // Connection probe works via AnalysisConnectionProbe.
        try await AnalysisConnectionProbe.run(provider: okProvider)

        // 2. max_tokens truncation retains partial text and throws clear truncation error.
        let truncatedLines = [
            #"data: {"type":"message_start","message":{"id":"msg_02"}}"#, "",
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Partial answer"}}"#, "",
            #"data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#, "",
            #"data: {"type":"message_stop"}"#, ""
        ]
        let truncProvider = AnthropicMessagesProvider(key: "fixture", model: "claude-sonnet-5-5", transport: ScriptedSSETransport(lines: truncatedLines))
        var partial = ""
        do {
            for try await delta in truncProvider.stream(request) { partial += delta }
            XCTFail("Expected truncation error")
        } catch {
            XCTAssertEqual(partial, "Partial answer")
            XCTAssertTrue(error.localizedDescription.contains("Partial text is retained"))
        }

        // 3. Premature EOF (no message_stop) retains partial text and throws.
        let eofLines = [
            #"data: {"type":"message_start","message":{"id":"msg_03"}}"#, "",
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Before drop"}}"#, ""
        ]
        let eofProvider = AnthropicMessagesProvider(key: "fixture", model: "claude-sonnet-5-5", transport: ScriptedSSETransport(lines: eofLines))
        var eofPartial = ""
        do {
            for try await delta in eofProvider.stream(request) { eofPartial += delta }
            XCTFail("Expected premature EOF error")
        } catch {
            XCTAssertEqual(eofPartial, "Before drop")
        }

        // 4. In-stream SSE error retains partial text, maps overloaded_error, preserves request_id, hides secret/content.
        let sseErrorLines = [
            #"data: {"type":"message_start","message":{"id":"msg_04"}}"#, "",
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Halfway"}}"#, "",
            #"data: {"type":"error","request_id":"req_abc123","error":{"type":"overloaded_error","message":"sk-ant-secret-body"}}"#, ""
        ]
        let errProvider = AnthropicMessagesProvider(key: "fixture", model: "claude-sonnet-5-5", transport: ScriptedSSETransport(lines: sseErrorLines))
        var errPartial = ""
        do {
            for try await delta in errProvider.stream(request) { errPartial += delta }
            XCTFail("Expected SSE error")
        } catch let failure as ServiceHTTPFailure {
            XCTAssertEqual(errPartial, "Halfway")
            XCTAssertEqual(failure.kind, .overloaded)
            XCTAssertEqual(failure.requestID, "req_abc123")
            XCTAssertEqual(failure.errorType, "overloaded_error")
            XCTAssertFalse(failure.localizedDescription.contains("sk-ant-secret"))
            XCTAssertFalse(failure.diagnosticSummary.contains("sk-ant-secret"))
            XCTAssertTrue(failure.diagnosticSummary.contains("req_abc123"))
        }

        // 5. Empty text stream fails even with message_stop + end_turn.
        let emptyLines = [
            #"data: {"type":"message_start","message":{"id":"msg_05"}}"#, "",
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":""}}"#, "",
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#, "",
            #"data: {"type":"message_stop"}"#, ""
        ]
        let emptyProvider = AnthropicMessagesProvider(key: "fixture", model: "claude-sonnet-5-5", transport: ScriptedSSETransport(lines: emptyLines))
        do {
            for try await _ in emptyProvider.stream(request) {}
            XCTFail("Expected empty stream error")
        } catch {}

        // 6. Distinct error mapping for 401 / 403 / 404 / 429 / 529.
        let statusCases: [(Int, String, ServiceHTTPFailure.Kind, OnboardingConnectionFailure)] = [
            (401, "authentication_error", .authentication, .authentication),
            (403, "permission_error", .permission, .permission),
            (404, "not_found_error", .model, .model),
            (429, "rate_limit_error", .rateLimit, .rateLimit),
            (529, "overloaded_error", .overloaded, .overloaded)
        ]
        for (status, type, expectedKind, expectedUI) in statusCases {
            let body = Data(#"{"type":"error","error":{"type":"\#(type)","message":"private-prompt-leak"}}"#.utf8)
            let failure = ServiceHTTPFailure(status: status, data: body, requestID: "req_\(status)")
            XCTAssertEqual(failure.kind, expectedKind)
            XCTAssertEqual(failure.requestID, "req_\(status)")
            XCTAssertEqual(OnboardingConnectionFailure.classify(failure), expectedUI)
            XCTAssertFalse(failure.localizedDescription.contains("private-prompt-leak"))
        }

        // 7. Cancellation propagates to underlying transport task.
        let cancelFlag = CancellationFlag()
        let slowTransport = CancellableSSETransport(flag: cancelFlag)
        let slowProvider = AnthropicMessagesProvider(key: "fixture", model: "claude-sonnet-5-5", transport: slowTransport)
        let consumer = Task {
            for try await _ in slowProvider.stream(request) {}
        }
        try await Task.sleep(for: .milliseconds(30))
        consumer.cancel()
        _ = await consumer.result
        try await Task.sleep(for: .milliseconds(30))
        let cancelled = await cancelFlag.wasCancelled
        XCTAssertTrue(cancelled, "Cancelling stream consumer must propagate to underlying HTTP transport")
    }

    func testRegionEndpointSwitchingAndOneClickKimiMigration() throws {
        // 1. Qwen / GLM / Kimi region options switch endpoints, isolate credentials, and update pricing/routes.
        var settings = AppSettings()
        settings.language = .english
        for service in [ReasoningService.qwen, .glm, .kimi] {
            settings.selectRecommendedAnalysisService(service)
            let options = service.regionOptions
            XCTAssertEqual(options.map(\.id), ["cn", "intl"])
            XCTAssertEqual(settings.selectedAnalysisRegion?.id, "cn")
            let cnCred = try settings.analysisCredentialReference()
            let originalModel = settings.analysisModel
            let originalThinking = settings.analysisThinking
            settings.selectAnalysisRegion(options[1])
            XCTAssertEqual(settings.selectedAnalysisRegion?.id, "intl")
            XCTAssertEqual(settings.analysisModel, originalModel, "Region switch must keep selected model")
            XCTAssertEqual(settings.analysisThinking, originalThinking, "Region switch must keep thinking mode")
            let intlCred = try settings.analysisCredentialReference()
            XCTAssertNotEqual(cnCred, intlCred, "Switching region must isolate Keychain credentials")
            if service == .qwen {
                XCTAssertEqual(settings.analysisStandardRoute, "qwen-intl")
                XCTAssertEqual(AnalysisPricing.display(settings)?.quote.currency, .usd)
                XCTAssertNil(AnalysisPerformance.selection(settings).matchingSample)
            }
            // Custom proxy URL stays unrecognized (nil) rather than overwritten.
            settings.presetConnection?.baseURL = "https://custom-proxy.example/v1"
            XCTAssertNil(settings.selectedAnalysisRegion)
        }

        // 2. One-click Kimi K2.6 migration switches to Kimi K3.1 Pro Highspeed (Low) while preserving endpoint & credential.
        var kimi = AppSettings()
        kimi.selectRecommendedAnalysisService(.kimi)
        XCTAssertEqual(kimi.analysisModel, "kimi-k3.1-pro-highspeed")
        kimi.selectAnalysisModel("kimi-k2.6")
        kimi.selectAnalysisRegion(ReasoningService.kimi.regionOptions[1]) // .ai intl
        XCTAssertEqual(kimi.analysisModel, "kimi-k2.6")
        let beforeURL = kimi.kimiConnection.baseURL
        let beforeCred = try kimi.analysisCredentialReference()
        kimi.migrateDeprecatedAnalysisModel()
        XCTAssertEqual(kimi.analysisModel, "kimi-k3.1-pro-highspeed")
        XCTAssertEqual(kimi.analysisThinking, .low)
        XCTAssertEqual(kimi.kimiConnection.baseURL, beforeURL)
        XCTAssertEqual(try kimi.analysisCredentialReference(), beforeCred)

        // Non-deprecated models are untouched.
        kimi.migrateDeprecatedAnalysisModel()
        XCTAssertEqual(kimi.analysisModel, "kimi-k3.1-pro-highspeed")
    }

    func testSevenNewProvidersEndpointsHeadersKeylessOllamaAndModelDiscovery() async throws {
        let answer = AnswerRequest(query: .formulate(question: "Synthetic check", context: ""), conversation: "", scenario: .interview, sources: [])

        // 1. URL joining for all 7 new providers.
        let expectedURLs: [(ReasoningService, String)] = [
            (.gemini, "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"),
            (.openRouter, "https://openrouter.ai/api/v1/chat/completions"),
            (.groq, "https://api.groq.com/openai/v1/chat/completions"),
            (.cerebras, "https://api.cerebras.ai/v1/chat/completions"),
            (.ollama, "http://localhost:11434/v1/chat/completions"),
            (.volcengine, "https://ark.cn-beijing.volces.com/api/v3/chat/completions"),
            (.siliconFlow, "https://api.siliconflow.cn/v1/chat/completions")
        ]
        for (service, expectedURL) in expectedURLs {
            var settings = AppSettings()
            settings.selectRecommendedAnalysisService(service)
            let provider = try XCTUnwrap(ReasoningProviderFactory.make(settings: settings, liveKey: nil, analysisKey: service == .ollama ? nil : "fixture-key") as? ChatCompletionsProvider)
            let request = try provider.httpRequest(answer)
            XCTAssertEqual(request.url?.absoluteString, expectedURL, service.rawValue)
            if service == .openRouter {
                XCTAssertEqual(request.value(forHTTPHeaderField: "HTTP-Referer"), ChatCompletionsProvider.openRouterReferer)
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Title"), ChatCompletionsProvider.openRouterTitle)
            } else {
                XCTAssertNil(request.value(forHTTPHeaderField: "HTTP-Referer"))
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Title"))
            }
            if service == .ollama {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer ollama")
            } else {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
            }
        }

        // 2. Gemini OpenAI-compatible wire filtering: reasoning_effort only, never thinking/enable_thinking/none.
        var gemini = AppSettings()
        gemini.selectRecommendedAnalysisService(.gemini)
        gemini.analysisThinking = .disabled // Must clamp to .low (Gemini 3/4 cannot disable thinking).
        XCTAssertEqual(gemini.analysisThinking, .low)
        let geminiProvider = try XCTUnwrap(ReasoningProviderFactory.make(settings: gemini, liveKey: nil, analysisKey: "gem-key") as? ChatCompletionsProvider)
        let geminiBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(geminiProvider.httpRequest(answer).httpBody)) as? [String: Any])
        XCTAssertEqual(geminiBody["reasoning_effort"] as? String, "low")
        XCTAssertNil(geminiBody["thinking"])
        XCTAssertNil(geminiBody["enable_thinking"])

        // 3. Ollama allows localhost/LAN HTTP, rejects remote HTTP, and works without a saved key.
        var ollama = AppSettings()
        ollama.selectRecommendedAnalysisService(.ollama)
        ollama.ollamaConnection.baseURL = "http://192.168.1.50:11434/v1"
        XCTAssertEqual(try ollama.ollamaConnection.endpoint(allowInsecureLocal: true).absoluteString, "http://192.168.1.50:11434/v1/chat/completions")
        ollama.ollamaConnection.baseURL = "http://example.com/v1"
        XCTAssertThrowsError(try ollama.ollamaConnection.endpoint(allowInsecureLocal: true))

        // 4. Volcengine Ark supports custom ep-xxxxxxxx endpoint IDs without injecting unknown reasoning params.
        var ark = AppSettings()
        ark.selectRecommendedAnalysisService(.volcengine)
        ark.selectAnalysisModel("ep-20261129-abcde")
        let arkProvider = try XCTUnwrap(ReasoningProviderFactory.make(settings: ark, liveKey: nil, analysisKey: "ark-key") as? ChatCompletionsProvider)
        let arkBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(arkProvider.httpRequest(answer).httpBody)) as? [String: Any])
        XCTAssertEqual(arkBody["model"] as? String, "ep-20261129-abcde")
        XCTAssertNil(arkBody["reasoning_effort"])
        XCTAssertNil(arkBody["thinking"])

        // 5. Model discovery parses both OpenAI /v1/models and Ollama /api/tags payloads.
        let openAIModelsPayload = Data(#"{"data":[{"id":"google/gemini-3.1-flash-lite"},{"id":"openai/gpt-6-sol"}]}"#.utf8)
        XCTAssertEqual(AnalysisModelDiscovery.parseModelIDs(from: openAIModelsPayload), ["google/gemini-3.1-flash-lite", "openai/gpt-6-sol"])
        let ollamaTagsPayload = Data(#"{"models":[{"name":"qwen3:8b"},{"name":"llama3.2:latest"}]}"#.utf8)
        XCTAssertEqual(AnalysisModelDiscovery.parseModelIDs(from: ollamaTagsPayload), ["qwen3:8b", "llama3.2:latest"])

        // 6. All 7 new providers persist and decode cleanly alongside legacy settings.
        var saved = AppSettings()
        saved.geminiConnection.model = "gemini-4-neon"
        saved.volcengineConnection.model = "ep-20261129-xyz"
        saved.ollamaConnection.baseURL = "http://127.0.0.1:11434/v1"
        let roundTripped = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(roundTripped.geminiConnection.model, "gemini-4-neon")
        XCTAssertEqual(roundTripped.volcengineConnection.model, "ep-20261129-xyz")
        XCTAssertEqual(roundTripped.ollamaConnection.baseURL, "http://127.0.0.1:11434/v1")

        // 7. Every non-discouraged catalog model on its default route has both speed/TTFT data and price (except local Ollama).
        for model in AnalysisModelCatalog.models where !model.notSuitableForRealTime {
            var s = AppSettings()
            s.selectAnalysisService(model.service)
            s.selectAnalysisModel(model.id)
            s.analysisThinking = model.recommendedThinking
            s.analysisProcessing = AnalysisModelCatalog.recommendedProcessing(for: model.service)
            if AnalysisPerformance.isDiscouragedForRealTime(s) { continue }
            if model.service != .ollama {
                let hasMetrics = AnalysisConfigurations.selection(s) != nil ||
                    AnalysisPerformance.selection(s).matchingSample != nil ||
                    AnalysisPerformance.estimatedRange(s) != nil
                XCTAssertTrue(hasMetrics, "Missing TTFT/speed data for \(model.service.rawValue)/\(model.id)")
                XCTAssertNotNil(AnalysisPricing.display(s), "Missing price for \(model.service.rawValue)/\(model.id)")
            }
        }
    }

    /// Opt-in Batch 3/4 audit renderer: captures the "Analysis & Answers" Settings page and Onboarding
    /// with synthetic data only across ZH/EN, min (860) and wide (1080) widths, plus Claude, Qwen region and error states.
    @MainActor func testRenderAnalysisSettingsPageAudit() async throws {
        let output = ProcessInfo.processInfo.environment["LIVECOPILOT_UI_ACCEPTANCE"] ?? ""
        guard !output.isEmpty, !output.hasPrefix("$(") else { throw XCTSkip("Opt-in Batch 3/4 audit rendering") }
        let root = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        func renderView<V: View>(_ name: String, view: V, size: NSSize) async throws {
            let host = NSHostingView(rootView: view.preferredColorScheme(.light))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.size, size, "Rendered view overflowed target window bounds for \(name)")
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent(name))
            window.orderOut(nil)
        }

        func render(_ name: String, app: AppCoordinator, size: NSSize) async throws {
            let view = SettingsView(coordinator: app, initialPage: .services, initialServiceRole: SettingsView.ServiceRole.analysisAndAnswers.rawValue)
            try await renderView(name, view: view, size: size)
        }

        for (tag, language) in [("zh", AppLanguage.simplifiedChinese), ("en", AppLanguage.english)] {
            let suite = "LiveCopilot-Audit-\(tag)-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let app = AppCoordinator(mock: true, emitMockConversation: false, mockDefaults: defaults,
                                     mockKnowledgeDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
            app.settings.language = language
            app.settings.selectRecommendedAnalysisService(.separateOpenAI)
            app.hasAPIKey = true
            app.hasAnalysisKey = true
            try await render("settings-analysis-\(tag)-860.png", app: app, size: NSSize(width: 860, height: 920))
            try await render("settings-analysis-\(tag)-1080.png", app: app, size: NSSize(width: 1080, height: 920))

            // Anthropic (Claude) unconfigured state
            app.settings.selectRecommendedAnalysisService(.anthropic)
            app.hasAnalysisKey = false
            try await render("settings-analysis-\(tag)-claude-860.png", app: app, size: NSSize(width: 860, height: 920))

            // Qwen with regional endpoint switcher
            app.settings.selectRecommendedAnalysisService(.qwen)
            app.hasAnalysisKey = true
            try await render("settings-analysis-\(tag)-qwen-region-860.png", app: app, size: NSSize(width: 860, height: 920))

            // Onboarding analysis step with unified featured recommendations
            app.settings.selectRecommendedAnalysisService(.separateOpenAI)
            app.onboarding.state.step = .analysis
            try await renderView("onboarding-analysis-\(tag)-1040.png",
                                 view: OnboardingView(coordinator: app, close: {}, beginListening: {}, beginTyping: {}),
                                 size: NSSize(width: 1040, height: 680))

            // Kimi K2.6 migration notice + connection error state (synthetic)
            if tag == "zh" {
                let errSuite = "LiveCopilot-Audit-Err-" + UUID().uuidString
                let errDefaults = try XCTUnwrap(UserDefaults(suiteName: errSuite))
                defer { errDefaults.removePersistentDomain(forName: errSuite) }
                let errApp = AppCoordinator(mock: true, mockReasoning: FailedServiceProbe(), emitMockConversation: false,
                                            mockDefaults: errDefaults, mockKnowledgeDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(errSuite))
                errApp.settings.language = .simplifiedChinese
                errApp.settings.selectRecommendedAnalysisService(.kimi)
                errApp.settings.selectAnalysisModel("kimi-k2.6")
                errApp.hasAnalysisKey = true
                _ = try? await errApp.testAnalysisConnection()
                try await render("settings-analysis-zh-kimi-error-860.png", app: errApp, size: NSSize(width: 860, height: 920))
                await errApp.shutdown()
            }
            await app.shutdown()
        }
    }
}

private actor StageRecorder {
    private(set) var stages: [PipelineTrace.Stage] = []
    func record(_ stage: PipelineTrace.Stage) { stages.append(stage) }
}

private actor CancellationFlag {
    private(set) var wasCancelled = false
    func markCancelled() { wasCancelled = true }
}

private struct ScriptedSSETransport: HTTPTransport {
    let lines: [String]
    func data(for request: URLRequest) async throws -> (Data, Int) { (Data(), 200) }
    func lines(for request: URLRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish()
        }
    }
}

private struct CancellableSSETransport: HTTPTransport {
    let flag: CancellationFlag
    func data(for request: URLRequest) async throws -> (Data, Int) { (Data(), 200) }
    func lines(for request: URLRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(#"data: {"type":"message_start","message":{"id":"msg_cancel"}}"#)
                continuation.yield("")
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
                await flag.markCancelled()
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private struct CredentialFailureTransport: HTTPTransport {
    let body: Data
    func data(for request: URLRequest) async throws -> (Data, Int) { (body, 429) }
    func lines(for request: URLRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(#"data: {"type":"response.failed","response":{"error":{"code":"insufficient_quota","message":"private-content"}}}"#)
            continuation.yield("")
            continuation.finish()
        }
    }
}

/// Each OpenAI place (speech recognition, analysis & answers, knowledge indexing) can keep its
/// own key or sync another place's. Synthetic keys in an in-memory store; no real Keychain.
final class OpenAIKeySharingTests: XCTestCase {
    private actor FakeKeychain {
        var items: [String: String] = [:]
        func read(_ reference: CredentialReference) -> CredentialState { CredentialState(key: items[reference.service]) }
        func save(_ value: String, _ reference: CredentialReference) { items[reference.service] = value }
        func remove(_ reference: CredentialReference) { items[reference.service] = nil }
    }

    func testOldSettingsKeepTheirKeySourcesAndNewOnesRoundTrip() throws {
        let shared = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"reasoningService":"sharedOpenAI"}"#.utf8))
        XCTAssertEqual(shared.openAIKeySource(for: .answers), .speech, "the old shared choice syncs from speech recognition")
        XCTAssertEqual(shared.openAIKeySource(for: .index), .speech, "indexing used the speech recognition key before")
        XCTAssertEqual(shared.openAIKeySource(for: .speech), .speech)
        XCTAssertEqual(try shared.analysisCredentialReference(), .live)
        let separate = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"reasoningService":"separateOpenAI"}"#.utf8))
        XCTAssertEqual(separate.openAIKeySource(for: .answers), .answers)
        XCTAssertEqual(try separate.analysisCredentialReference(), .separateOpenAI)

        var settings = AppSettings()
        settings.selectAnalysisService(.separateOpenAI)
        settings.setOpenAIKeySource(.index, for: .answers)
        settings.setOpenAIKeySource(.answers, for: .speech)
        settings.setOpenAIKeySource(.index, for: .index)
        XCTAssertEqual(try settings.analysisCredentialReference(), .embeddingOpenAI)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(OpenAIKeySlot.allCases.map(decoded.openAIKeySource), [.answers, .index, .index])
        settings.setOpenAIKeySource(.speech, for: .answers)
        XCTAssertEqual(settings.reasoningService, .sharedOpenAI)
        settings.setOpenAIKeySource(.answers, for: .answers)
        XCTAssertEqual(settings.reasoningService, .separateOpenAI)
        XCTAssertEqual(try settings.analysisCredentialReference(), .separateOpenAI)
        XCTAssertEqual(Set(OpenAIKeySlot.allCases.map { $0.reference.service }).count, 3, "three distinct Keychain slots")
    }

    @MainActor func testAKeySavedInOnePlaceServesThePlacesThatSyncIt() async throws {
        let keychain = FakeKeychain()
        let suite = "LiveCopilot-KeySharing-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppCoordinator(mock: true, emitMockConversation: false, mockDefaults: defaults,
                                 mockKnowledgeDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
                                 credentialReader: { reference, _ in await keychain.read(reference) },
                                 credentialSaver: { value, reference in await keychain.save(value, reference) },
                                 credentialRemover: { reference in await keychain.remove(reference) })
        app.settings.listeningService = .openAI
        app.settings.embeddingService = .openAI
        app.settings.selectAnalysisService(.separateOpenAI)
        await app.refreshKeyState()?.value
        await app.refreshIndexKeyState()?.value
        await app.refreshAnalysisKeyState()?.value
        XCTAssertFalse(app.hasAPIKey); XCTAssertFalse(app.hasIndexKey); XCTAssertFalse(app.hasAnalysisKey)

        // Saved once in Analysis & answers.
        try await app.saveCredential("synthetic-answers-key", analysis: true)
        XCTAssertTrue(app.hasAnalysisKey)
        XCTAssertEqual(app.savedOpenAIKeySlots, [.answers])
        XCTAssertFalse(app.hasAPIKey, "speech keeps its own (empty) slot until it chooses to sync")

        // Speech recognition and indexing sync it.
        app.settings.setOpenAIKeySource(.answers, for: .speech)
        app.settings.setOpenAIKeySource(.answers, for: .index)
        await app.refreshKeyState()?.value
        await app.refreshIndexKeyState()?.value
        XCTAssertTrue(app.hasAPIKey); XCTAssertTrue(app.hasIndexKey)
        XCTAssertEqual(Set(app.placesSyncing(from: .answers, excluding: .answers)), [.speech, .index])
        let stored = await keychain.items
        XCTAssertEqual(stored.count, 1, "syncing references the slot; the key is not copied")

        // Removing it at the source empties every place that reads it, at once.
        try await app.removeCredential(analysis: true)
        XCTAssertFalse(app.hasAnalysisKey); XCTAssertFalse(app.hasAPIKey); XCTAssertFalse(app.hasIndexKey)
        XCTAssertTrue(app.savedOpenAIKeySlots.isEmpty)

        // Saving again in indexing's own slot does not touch places syncing elsewhere.
        app.settings.setOpenAIKeySource(.index, for: .index)
        try await app.saveCredential("synthetic-index-key", analysis: false, place: .index)
        XCTAssertTrue(app.hasIndexKey)
        XCTAssertFalse(app.hasAPIKey, "speech still syncs answers, which is empty")
        XCTAssertEqual(app.savedOpenAIKeySlots, [.index])
        let afterIndex = await keychain.items
        XCTAssertEqual(afterIndex[CredentialReference.embeddingOpenAI.service], "synthetic-index-key")
        await app.shutdown()
    }
}
