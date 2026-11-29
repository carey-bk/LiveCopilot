import Foundation

/// DeepSeek, Qwen, GLM, Kimi and services implementing the OpenAI Chat Completions wire format.
/// Deliberately displays final content only, never reasoning_content.
struct ChatCompletionsProvider: ReasoningProvider {
    let key: String
    let model: String
    let endpoint: URL
    var service = ReasoningService.compatible
    var thinking = AnalysisThinking.modelDefault
    var deepSeekEffort: String? = nil
    var transport: any HTTPTransport = URLSessionTransport()

    static let openRouterReferer = "https://github.com/carey-bk/LiveCopilot"
    static let openRouterTitle = "LiveCopilot"
    static let ollamaPlaceholderKey = "ollama"

    func httpRequest(_ answer: AnswerRequest) throws -> URLRequest {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey: String
        if !trimmedKey.isEmpty {
            effectiveKey = trimmedKey
        } else if !service.requiresAPIKey {
            effectiveKey = Self.ollamaPlaceholderKey
        } else {
            throw CopilotError.message("Configure the analysis service API key in Services.")
        }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CopilotError.message("Enter an analysis model name in Services.") }
        var body: [String: Any] = ["model": model, "stream": true, "max_tokens": answer.sessionTitleInput == nil ? 4096 : 1024,
            "messages": [["role": "system", "content": answer.instructions], ["role": "user", "content": answer.input]]]
        // Do not send another vendor's optional fields or fixed sampling parameters.
        if let requested = deepSeekEffort {
            let mode = AnalysisModelCatalog.normalized(requested, model: model, service: .deepSeek)
            if mode != .modelDefault, let spec = AnalysisModelCatalog.model(model, service: .deepSeek) {
                applyThinking(mode, style: spec.wireStyle, to: &body)
            }
        }
        let normalizedThinking = service.normalizedThinking(thinking, model: model)
        if normalizedThinking != .modelDefault, let spec = AnalysisModelCatalog.model(model, service: service) {
            applyThinking(normalizedThinking, style: spec.wireStyle, to: &body)
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"; request.timeoutInterval = 90
        request.setValue("Bearer \(effectiveKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if service == .openRouter {
            request.setValue(Self.openRouterReferer, forHTTPHeaderField: "HTTP-Referer")
            request.setValue(Self.openRouterTitle, forHTTPHeaderField: "X-Title")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func applyThinking(_ mode: AnalysisThinking, style: ThinkingWireStyle, to body: inout [String: Any]) {
        switch style {
        case .deepSeekToggleAndEffort, .glmToggleAndEffort:
            body["thinking"] = ["type": mode == .disabled ? "disabled" : "enabled"]
            if let effort = mode.effort { body["reasoning_effort"] = effort }
        case .qwenToggleAndEffort:
            body["enable_thinking"] = mode != .disabled
            if let effort = mode.effort { body["reasoning_effort"] = effort }
        case .kimiToggleOnly:
            body["thinking"] = ["type": mode == .disabled ? "disabled" : "enabled"]
        case .kimiEffortOnly, .effortOnly:
            if let effort = mode.effort { body["reasoning_effort"] = effort }
        case .responsesEffort, .anthropicAdaptive, .none:
            break
        }
    }

    func stream(_ request: AnswerRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let http = try httpRequest(request)
                    var parser = ServerSentEvents(), completed = false, hadText = false
                    var reportedService = false, reportedReasoning = false
                    func handle(_ payload: String) async throws {
                        if payload == "[DONE]" { completed = true; return }
                        guard let data = payload.data(using: .utf8),
                              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                            throw CopilotError.message("Malformed reasoning stream. Retry this question.")
                        }
                        if let errorValue = object["error"], !(errorValue is NSNull) {
                            throw ServiceHTTPFailure(status: 0, data: data)
                        }
                        guard let choices = object["choices"] as? [[String: Any]] else {
                            throw CopilotError.message("Malformed reasoning stream. Retry this question.")
                        }
                        if !reportedService {
                            reportedService = true
                            await request.onStreamProgress?(.firstServiceEvent, ProcessInfo.processInfo.systemUptime)
                        }
                        for choice in choices where (choice["index"] as? Int ?? 0) == 0 {
                            if !reportedReasoning, let delta = choice["delta"] as? [String: Any],
                               let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty {
                                reportedReasoning = true
                                await request.onStreamProgress?(.reasoningStarted, ProcessInfo.processInfo.systemUptime)
                            }
                            if let delta = choice["delta"] as? [String: Any], let content = delta["content"] as? String, !content.isEmpty {
                                hadText = true; continuation.yield(content)
                            }
                            if let reason = choice["finish_reason"] as? String, !reason.isEmpty {
                                guard reason == "stop" else {
                                    throw CopilotError.message("The analysis answer was interrupted or exceeded its limit. Partial text is retained; retry.")
                                }
                                completed = true
                            }
                        }
                    }
                    for try await line in transport.lines(for: http) {
                        try Task.checkCancellation()
                        if let event = parser.consume(line) { try await handle(event) }
                        if completed { break }
                    }
                    if let event = parser.finish() { try await handle(event) }
                    guard completed && hadText else { throw CopilotError.message("Reasoning stream ended without a complete answer. Check the network and retry.") }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

enum ReasoningProviderFactory {
    static func make(settings: AppSettings, liveKey: String?, analysisKey: String?, transport: any HTTPTransport = URLSessionTransport()) throws -> any ReasoningProvider {
        // A non-OpenAI service must never inherit the Live key.
        let rawKey = settings.reasoningService == .sharedOpenAI ? liveKey : analysisKey
        let trimmed = rawKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let key: String
        if !trimmed.isEmpty {
            key = trimmed
        } else if !settings.reasoningService.requiresAPIKey {
            key = ChatCompletionsProvider.ollamaPlaceholderKey
        } else {
            throw CopilotError.message("Configure the analysis service API key in Services.")
        }
        switch settings.reasoningService {
        case .sharedOpenAI, .separateOpenAI:
            return OpenAIReasoningProvider(key: key, model: settings.reasoningModel, effort: settings.reasoningEffort, processing: settings.analysisProcessing, transport: transport)
        case .anthropic:
            return AnthropicMessagesProvider(key: key, model: settings.anthropicModel, effort: settings.anthropicEffort, transport: transport)
        case .deepSeek:
            return ChatCompletionsProvider(key: key, model: settings.deepSeekModel, endpoint: URL(string: "https://api.deepseek.com/chat/completions")!, deepSeekEffort: settings.deepSeekEffort, transport: transport)
        case _ where settings.reasoningService.isPreset:
            let connection = settings.presetConnection!
            return ChatCompletionsProvider(key: key, model: connection.model,
                                           endpoint: try connection.endpoint(allowInsecureLocal: settings.reasoningService.allowsLocalHTTP),
                                           service: settings.reasoningService, thinking: connection.thinking, transport: transport)
        case .compatible:
            return ChatCompletionsProvider(key: key, model: settings.compatibleModel, endpoint: try settings.compatibleEndpoint(), transport: transport)
        default:
            return OpenAIReasoningProvider(key: key, model: settings.reasoningModel, effort: settings.reasoningEffort, processing: settings.analysisProcessing, transport: transport)
        }
    }
}

/// Fetches available model IDs from OpenAI-compatible `/models` or Ollama `/api/tags`.
enum AnalysisModelDiscovery {
    static func fetchModels(service: ReasoningService, baseURL: String, key: String?, transport: any HTTPTransport = URLSessionTransport()) async throws -> [String] {
        let urls = try ServiceEndpoint.modelDiscoveryEndpoints(baseURL: baseURL, service: service)
        var lastError: Error?
        for url in urls {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 15
            let trimmedKey = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmedKey.isEmpty {
                request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            } else if service == .ollama {
                request.setValue("Bearer \(ChatCompletionsProvider.ollamaPlaceholderKey)", forHTTPHeaderField: "Authorization")
            }
            if service == .openRouter {
                request.setValue(ChatCompletionsProvider.openRouterReferer, forHTTPHeaderField: "HTTP-Referer")
                request.setValue(ChatCompletionsProvider.openRouterTitle, forHTTPHeaderField: "X-Title")
            }
            do {
                let (data, status) = try await transport.data(for: request)
                try OpenAIHTTP.check(status, data: data)
                let ids = parseModelIDs(from: data)
                if !ids.isEmpty || url == urls.last { return ids }
            } catch {
                lastError = error
            }
        }
        throw lastError ?? CopilotError.message("Unable to fetch model list from the endpoint.")
    }

    static func parseModelIDs(from data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var seen = Set<String>()
        var ids: [String] = []
        if let items = object["data"] as? [[String: Any]] {
            for item in items {
                if let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty, seen.insert(id).inserted {
                    ids.append(id)
                }
            }
        } else if let models = object["models"] as? [[String: Any]] {
            for item in models {
                if let name = ((item["name"] as? String) ?? (item["model"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty, seen.insert(name).inserted {
                    ids.append(name)
                }
            }
        }
        return ids
    }
}
