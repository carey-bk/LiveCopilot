import Foundation

protocol HTTPTransport {
    func data(for request: URLRequest) async throws -> (Data, Int)
    func lines(for request: URLRequest) -> AsyncThrowingStream<String, Error>
}

struct URLSessionTransport: HTTPTransport {
    let session: URLSession
    let maxJSONBodyBytes: Int
    init(session: URLSession = .shared, maxJSONBodyBytes: Int = OpenAIHTTP.maxJSONErrorBytes) {
        self.session = session
        self.maxJSONBodyBytes = max(1, maxJSONBodyBytes)
    }
    func data(for request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
    func lines(for request: URLRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    let httpResponse = response as? HTTPURLResponse
                    let status = httpResponse?.statusCode ?? 0
                    if !(200..<300).contains(status) {
                        var errorData = Data()
                        for try await byte in bytes {
                            if errorData.count & 0x3FF == 0 { try Task.checkCancellation() }
                            errorData.append(byte)
                            if errorData.count >= maxJSONBodyBytes { break }
                        }
                        let requestID = httpResponse?.value(forHTTPHeaderField: "request-id") ?? httpResponse?.value(forHTTPHeaderField: "x-request-id")
                        try OpenAIHTTP.check(status, data: errorData, requestID: requestID)
                    }
                    if OpenAIHTTP.isJSONContentType(httpResponse?.value(forHTTPHeaderField: "Content-Type")) {
                        var jsonData = Data()
                        for try await byte in bytes {
                            if jsonData.count & 0x3FF == 0 { try Task.checkCancellation() }
                            if jsonData.count >= maxJSONBodyBytes {
                                throw CopilotError.message("Service returned an oversized JSON error response. Check your account, model access, or retry.")
                            }
                            jsonData.append(byte)
                        }
                        try OpenAIHTTP.checkJSONErrorBody(jsonData)
                        throw CopilotError.message("Service returned JSON instead of a reasoning stream. Check the endpoint and model configuration.")
                    }
                    var framer = StreamingLines()
                    for try await byte in bytes {
                        if let line = try framer.consume(byte) {
                            try Task.checkCancellation()
                            continuation.yield(line)
                        }
                    }
                    if let line = try framer.finish() { continuation.yield(line) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

enum OpenAIHTTP {
    static let maxJSONErrorBytes = 262_144
    static func isJSONContentType(_ header: String?) -> Bool {
        guard let header else { return false }
        let mediaType = header.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return mediaType == "application/json" || mediaType == "text/json" || mediaType.hasSuffix("+json")
    }
    static func request(path: String, key: String, body: [String: Any]) throws -> URLRequest {
        guard !key.isEmpty else { throw CopilotError.message("Add an OpenAI API key in Settings, or launch with OPENAI_API_KEY.") }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/\(path)")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
    static func check(_ status: Int, data: Data? = nil, requestID: String? = nil) throws {
        guard (200..<300).contains(status) else { throw ServiceHTTPFailure(status: status, data: data, requestID: requestID) }
    }
    static func checkJSONErrorBody(_ data: Data) throws {
        let payload = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        if let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
           let errorValue = object["error"], !(errorValue is NSNull) {
            throw ServiceHTTPFailure(status: 0, data: payload)
        }
    }

}

struct OpenAIEmbeddingProvider: EmbeddingProvider {
    let key: String
    let model: String
    var transport: any HTTPTransport = URLSessionTransport()
    func embed(_ texts: [String]) async throws -> [[Float]] {
        guard !texts.isEmpty else { return [] }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else { throw CopilotError.message("Enter an embedding model name in Services.") }
        let request = try OpenAIHTTP.request(path: "embeddings", key: key,
                                             body: ["model": trimmedModel, "input": texts, "encoding_format": "float"])
        let (data, status) = try await transport.data(for: request)
        try OpenAIHTTP.check(status, data: data)
        struct Response: Decodable {
            struct Item: Decodable { let index: Int; let embedding: [Float] }
            let data: [Item]
        }
        let decoded: Response
        do { decoded = try JSONDecoder().decode(Response.self, from: data) }
        catch { throw CopilotError.message("OpenAI returned malformed embeddings.") }
        let rows = decoded.data.sorted { $0.index < $1.index }
        guard rows.map(\.index) == Array(texts.indices), let dimension = rows.first?.embedding.count,
              dimension > 0, rows.allSatisfy({ $0.embedding.count == dimension && $0.embedding.allSatisfy(\.isFinite) }) else {
            throw CopilotError.message("OpenAI returned missing or incompatible embedding vectors.")
        }
        return rows.map(\.embedding)
    }
}

/// Foundation's AsyncBytes.lines omits empty lines, which destroys SSE event
/// boundaries. Frame the original UTF-8 bytes, preserving LF, CRLF and CR blanks.
struct StreamingLines {
    private var bytes: [UInt8] = []
    private var afterCR = false
    private var isFirstLine = true
    mutating func consume(_ byte: UInt8) throws -> String? {
        if afterCR {
            afterCR = false
            if byte == 10 { return nil }
        }
        if byte == 10 || byte == 13 {
            afterCR = byte == 13
            return try flush()
        }
        guard bytes.count < 1_048_576 else { throw CopilotError.message("Reasoning stream contained an oversized event. Retry this question.") }
        bytes.append(byte)
        return nil
    }
    mutating func finish() throws -> String? { bytes.isEmpty ? nil : try flush() }
    private mutating func flush() throws -> String {
        defer {
            bytes.removeAll(keepingCapacity: true)
            isFirstLine = false
        }
        let slice: ArraySlice<UInt8>
        if isFirstLine && bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            slice = bytes.dropFirst(3)
        } else {
            slice = bytes[...]
        }
        guard let text = String(bytes: slice, encoding: .utf8) else {
            throw CopilotError.message("Reasoning stream contained invalid text encoding. Retry this question.")
        }
        return text
    }
}

/// SSE data is dispatched on the blank lines preserved by StreamingLines.
struct ServerSentEvents {
    private var data: [String] = []
    mutating func consume(_ line: String) -> String? {
        if line.isEmpty {
            defer { data = [] }
            return data.isEmpty ? nil : data.joined(separator: "\n")
        }
        if line.hasPrefix("data:") {
            let payload = String(line.dropFirst(5))
            data.append(payload.hasPrefix(" ") ? String(payload.dropFirst()) : payload)
        }
        return nil
    }
    mutating func finish() -> String? { consume("") }
}

struct OpenAIReasoningProvider: ReasoningProvider {
    let key: String
    let model: String
    var effort = "low"
    var processing = AnalysisProcessing.standard
    var transport: any HTTPTransport = URLSessionTransport()
    func httpRequest(_ request: AnswerRequest) throws -> URLRequest {
        var body: [String: Any] = ["model": model, "instructions": request.instructions,
            "input": request.input, "stream": true, "store": false, "max_output_tokens": request.sessionTitleInput == nil ? 2800 : 1024]
        let mode = AnalysisModelCatalog.normalized(effort, model: model, service: .separateOpenAI)
        if mode != .modelDefault { body["reasoning"] = ["effort": mode.referenceKey] }
        // Explicit Standard when unchecked; an account-level Fast default must
        // not silently change the price shown by the application.
        body["service_tier"] = processing.wireValue
        return try OpenAIHTTP.request(path: "responses", key: key, body: body)
    }
    func stream(_ request: AnswerRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let http = try httpRequest(request)
                    var parser = ServerSentEvents(), completed = false, hadText = false
                    var reportedService = false, reportedReasoning = false
                    func handle(_ payload: String) async throws {
                        if payload == "[DONE]" { return }
                        guard let data = payload.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                            throw CopilotError.message("Malformed reasoning stream. Retry this question.")
                        }
                        if let errorValue = obj["error"], !(errorValue is NSNull), (obj["type"] as? String) != "response.failed" {
                            let failure = errorValue as? [String: Any] ?? obj
                            throw ServiceHTTPFailure(status: 0, data: try? JSONSerialization.data(withJSONObject: failure))
                        }
                        guard let type = obj["type"] as? String else {
                            throw CopilotError.message("Malformed reasoning stream. Retry this question.")
                        }
                        if !reportedService {
                            reportedService = true
                            await request.onStreamProgress?(.firstServiceEvent, ProcessInfo.processInfo.systemUptime)
                        }
                        if !reportedReasoning, type == "response.output_item.added",
                           let item = obj["item"] as? [String: Any], item["type"] as? String == "reasoning" {
                            reportedReasoning = true
                            await request.onStreamProgress?(.reasoningStarted, ProcessInfo.processInfo.systemUptime)
                        }
                        switch type {
                        case "response.output_text.delta", "response.refusal.delta":
                            if let delta = obj["delta"] as? String { hadText = hadText || !delta.isEmpty; continuation.yield(delta) }
                        case "response.completed": completed = true
                        case "response.failed", "error":
                            let failure = (obj["response"] as? [String: Any])?["error"] as? [String: Any] ?? obj["error"] as? [String: Any] ?? obj
                            throw ServiceHTTPFailure(status: 0, data: try? JSONSerialization.data(withJSONObject: failure))
                        case "response.incomplete": throw CopilotError.message("The answer was cut short. Partial text is retained; retry or choose a lower reasoning effort.")
                        default: break
                        }
                    }
                    for try await line in transport.lines(for: http) {
                        try Task.checkCancellation()
                        if let event = parser.consume(line) { try await handle(event) }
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

/// One short synthetic input verifies authentication, model access and a usable vector response.
enum EmbeddingConnectionProbe {
    static func run(provider: any EmbeddingProvider) async throws {
        let vectors = try await provider.embed(["Connection test"])
        try Task.checkCancellation()
        guard vectors.count == 1, let vector = vectors.first, !vector.isEmpty,
              vector.allSatisfy(\.isFinite) else {
            throw CopilotError.message("OpenAI returned missing or incompatible embedding vectors.")
        }
    }
}
