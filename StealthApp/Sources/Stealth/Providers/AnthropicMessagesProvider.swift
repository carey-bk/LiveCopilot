import Foundation

/// Native Anthropic Messages API adapter (`POST https://api.anthropic.com/v1/messages`).
/// Reuses `HTTPTransport` and `ServerSentEvents`; never logs or exposes request/answer text or API keys.
struct AnthropicMessagesProvider: ReasoningProvider {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"

    let key: String
    let model: String
    var effort = "low"
    var transport: any HTTPTransport = URLSessionTransport()

    func httpRequest(_ answer: AnswerRequest) throws -> URLRequest {
        guard !key.isEmpty else { throw CopilotError.message("Configure the analysis service API key in Services.") }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else { throw CopilotError.message("Enter an analysis model name in Services.") }
        var body: [String: Any] = [
            "model": trimmedModel,
            "stream": true,
            "max_tokens": answer.sessionTitleInput == nil ? 4096 : 1024,
            "system": answer.instructions,
            "messages": [["role": "user", "content": answer.input]]
        ]
        // Known Claude models use adaptive thinking + output_config.effort.
        // Omit sampling parameters (temperature / top_p / top_k return 400 on this API version).
        let mode = AnalysisModelCatalog.normalized(effort, model: trimmedModel, service: .anthropic)
        if mode != .modelDefault {
            body["thinking"] = ["type": "adaptive"]
            if let wireEffort = mode.effort {
                body["output_config"] = ["effort": wireEffort]
            }
        }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func stream(_ request: AnswerRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let http = try httpRequest(request)
                    var parser = ServerSentEvents()
                    var sawMessageStop = false
                    var stopReason: String?
                    var hadText = false
                    var reportedService = false
                    var reportedReasoning = false

                    func handle(_ payload: String) async throws {
                        guard let data = payload.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let type = obj["type"] as? String else {
                            throw CopilotError.message("Malformed reasoning stream. Retry this question.")
                        }
                        switch type {
                        case "message_start":
                            if !reportedService {
                                reportedService = true
                                await request.onStreamProgress?(.firstServiceEvent, ProcessInfo.processInfo.systemUptime)
                            }
                        case "content_block_start":
                            if !reportedReasoning,
                               let block = obj["content_block"] as? [String: Any],
                               let blockType = block["type"] as? String,
                               blockType == "thinking" || blockType == "redacted_thinking" {
                                reportedReasoning = true
                                await request.onStreamProgress?(.reasoningStarted, ProcessInfo.processInfo.systemUptime)
                            }
                        case "content_block_delta":
                            guard let delta = obj["delta"] as? [String: Any],
                                  let deltaType = delta["type"] as? String else { return }
                            if deltaType == "thinking_delta" {
                                if !reportedReasoning {
                                    reportedReasoning = true
                                    await request.onStreamProgress?(.reasoningStarted, ProcessInfo.processInfo.systemUptime)
                                }
                            } else if deltaType == "text_delta",
                                      let text = delta["text"] as? String, !text.isEmpty {
                                hadText = true
                                continuation.yield(text)
                            }
                        case "message_delta":
                            if let delta = obj["delta"] as? [String: Any],
                               let reason = delta["stop_reason"] as? String, !reason.isEmpty {
                                stopReason = reason
                            }
                        case "message_stop":
                            sawMessageStop = true
                        case "error":
                            let requestID = obj["request_id"] as? String
                            throw ServiceHTTPFailure(status: 0, data: data, requestID: requestID)
                        case "ping", "content_block_stop":
                            break
                        default:
                            // Skip unknown event types per Anthropic streaming evolution guidance.
                            break
                        }
                    }

                    for try await line in transport.lines(for: http) {
                        try Task.checkCancellation()
                        if let event = parser.consume(line) { try await handle(event) }
                        if sawMessageStop { break }
                    }
                    if !sawMessageStop, let event = parser.finish() { try await handle(event) }
                    if let reason = stopReason {
                        if reason == "max_tokens" {
                            throw CopilotError.message("The answer was cut short. Partial text is retained; retry or choose a lower reasoning effort.")
                        }
                        guard reason == "end_turn" || reason == "stop_sequence" else {
                            throw CopilotError.message("The analysis answer was interrupted or exceeded its limit. Partial text is retained; retry.")
                        }
                    }
                    guard sawMessageStop && hadText else {
                        throw CopilotError.message("Reasoning stream ended without a complete answer. Check the network and retry.")
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
