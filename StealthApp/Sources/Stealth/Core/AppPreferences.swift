import Foundation

enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system, english, simplifiedChinese, traditionalChinese
    var id: String { rawValue }
    var usesChinese: Bool {
        switch self {
        case .system: return Locale.preferredLanguages.first?.hasPrefix("zh") == true
        case .english: return false
        case .simplifiedChinese, .traditionalChinese: return true
        }
    }
    static func isTraditional(_ identifier: String) -> Bool {
        let parts = identifier.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-")
        guard parts.first == "zh" else { return false }
        if parts.contains("hans") { return false }
        return parts.contains("hant") || parts.contains("tw") || parts.contains("hk") || parts.contains("mo")
    }
    var usesTraditionalChinese: Bool {
        self == .traditionalChinese || (self == .system && Self.isTraditional(Locale.preferredLanguages.first ?? "en"))
    }
    var locale: Locale { Locale(identifier: usesTraditionalChinese ? "zh-Hant" : usesChinese ? "zh-Hans" : "en") }

    /// Application-owned interface copy only; never apply to user content.
    func interfaceText(_ text: String) -> String {
        guard usesTraditionalChinese else { return text }
        return text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? text
    }
}

/// GPT-Live-1 has no hard input-transcript language selector. This preference
/// steers its session instructions; unrestricted sends no language guidance.
enum LiveSpeechLanguage: String, Codable, CaseIterable, Identifiable {
    case chinese, english, mixed, unrestricted
    var id: String { rawValue }
    var instruction: String? {
        switch self {
        case .chinese:
            return "Expect primarily Mandarin Chinese. Write spoken Mandarin in Simplified Chinese. Preserve English names and technical terms only when actually spoken. Do not translate or invent words to fit this preference."
        case .english:
            return "Expect primarily English, including accented English. Write spoken English in English. Preserve Mandarin only when it is clearly spoken. Do not translate or invent words to fit this preference."
        case .mixed:
            return "Expect Mandarin Chinese and English, possibly alternating within one sentence. Write each spoken span in its original language: Simplified Chinese for Mandarin and English for English. Keep actually spoken English names and technical terms. Do not translate."
        case .unrestricted:
            return nil
        }
    }
}

enum AppBackground: String, Codable, CaseIterable, Identifiable {
    // Display order, most see-through first. Raw values are what settings store; never rename them.
    case liquidGlass, glass, frosted, white
    var id: String { rawValue }
    /// Liquid Glass needs macOS 26; earlier systems offer the other three.
    static var available: [AppBackground] {
        if #available(macOS 26, *) { return allCases }
        return [.glass, .frosted, .white]
    }
    /// What is actually drawn: a saved Liquid Glass choice falls back to glass before macOS 26.
    var effective: AppBackground { Self.available.contains(self) ? self : .glass }
    var usesLightAppearance: Bool { effective != .glass && effective != .liquidGlass }
    var label: String {
        switch self {
        case .glass: return "Frosted glass"
        case .frosted: return "Soft frosted"
        case .white: return "Solid white"
        case .liquidGlass: return "Liquid Glass"
        }
    }
    var detail: String {
        switch self {
        case .glass: return "Frosted glass blurs what is behind the window and lets more of it show through; follows light and dark mode."
        case .frosted: return "Soft frosted keeps a hint of the background with a light veil for clearer text."
        case .white: return "Solid white keeps dark text readable over any wallpaper."
        case .liquidGlass: return "Liquid Glass uses the macOS 26 material, refracting and adapting to what is behind the window."
        }
    }
}

enum ReasoningService: String, Codable, CaseIterable, Identifiable {
    case sharedOpenAI, separateOpenAI, anthropic, gemini, deepSeek, qwen, glm, kimi, volcengine, openRouter, groq, cerebras, siliconFlow, ollama, compatible
    var id: String { rawValue }
    var label: String {
        switch self {
        case .sharedOpenAI: return "Use Live service's OpenAI"
        case .separateOpenAI: return "OpenAI · separate key"
        case .anthropic: return "Anthropic"
        case .gemini: return "Google · Gemini"
        case .deepSeek: return "DeepSeek"
        case .qwen: return "Qwen"
        case .glm: return "GLM · Zhipu"
        case .kimi: return "Kimi · Moonshot"
        case .volcengine: return "Volcengine · Ark"
        case .openRouter: return "OpenRouter"
        case .groq: return "Groq"
        case .cerebras: return "Cerebras"
        case .siliconFlow: return "SiliconFlow"
        case .ollama: return "Ollama · Local"
        case .compatible: return "OpenAI-compatible"
        }
    }
    var requiresAPIKey: Bool { self != .ollama }
    var allowsLocalHTTP: Bool { self == .ollama }
    var supportsModelDiscovery: Bool { self == .ollama || self == .openRouter }
}

/// Persist identity only; secret bytes never belong in settings or URLs.
struct CredentialReference: Equatable, Sendable {
    let service: String
    var accountSuffix = ""
    var account: String { NSUserName() + accountSuffix }
    static let live = Self(service: "LiveCopilot-OpenAI")
    static let separateOpenAI = Self(service: "LiveCopilot-Reasoning-OpenAI")
    static let anthropic = Self(service: "LiveCopilot-Reasoning-Anthropic")
    static let deepSeek = Self(service: "LiveCopilot-Reasoning-DeepSeek")
}

extension AppSettings {
    var analysisModel: String {
        switch reasoningService {
        case .sharedOpenAI, .separateOpenAI: return reasoningModel
        case .anthropic: return anthropicModel
        case .deepSeek: return deepSeekModel
        case _ where reasoningService.isPreset: return presetConnection!.model
        case .compatible: return compatibleModel
        default: return reasoningModel
        }
    }
    func analysisCredentialReference() throws -> CredentialReference {
        switch reasoningService {
        case .sharedOpenAI: return .live
        case .separateOpenAI: return .separateOpenAI
        case .anthropic: return .anthropic
        case .deepSeek: return .deepSeek
        case _ where reasoningService.isPreset:
            return CredentialReference(service: "LiveCopilot-Reasoning-" + reasoningService.rawValue,
                                       accountSuffix: "|" + (try presetConnection!.endpoint(allowInsecureLocal: reasoningService.allowsLocalHTTP)).absoluteString)
        case .compatible:
            // Editing a destination cannot silently reuse the previous host's key.
            return CredentialReference(service: "LiveCopilot-Reasoning-Compatible", accountSuffix: "|" + (try compatibleEndpoint()).absoluteString)
        default:
            return .separateOpenAI
        }
    }
    func compatibleEndpoint() throws -> URL {
        try ServiceEndpoint.make(baseURL: compatibleBaseURL, path: compatiblePath)
    }
}

enum ServiceEndpoint {
    static func isLocalHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h == "127.0.0.1" || h == "::1" || h == "[::1]" || h.hasSuffix(".local") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 && parts.allSatisfy({ (0...255).contains($0) }) {
            if parts[0] == 10 { return true }
            if parts[0] == 192 && parts[1] == 168 { return true }
            if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        }
        return false
    }

    static func make(baseURL: String, path: String, allowInsecureLocal: Bool = false) throws -> URL {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = path.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/")))
        guard var c = URLComponents(string: base),
              let rawScheme = c.scheme?.lowercased(),
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil, !path.isEmpty,
              !path.contains("://"), !path.contains("?"), !path.contains("#"),
              !path.split(separator: "/").contains("..") else {
            throw CopilotError.message(allowInsecureLocal
                ? "Enter a valid local HTTP or HTTPS base URL without credentials, query parameters or fragments."
                : "Enter an HTTPS base URL and API path without credentials, query parameters or fragments.")
        }
        let schemeOK = rawScheme == "https" || (allowInsecureLocal && rawScheme == "http" && isLocalHost(host))
        guard schemeOK else {
            throw CopilotError.message(allowInsecureLocal
                ? "HTTP is only allowed for localhost or local network addresses; use HTTPS for remote hosts."
                : "Enter an HTTPS base URL and API path without credentials, query parameters or fragments.")
        }
        c.scheme = rawScheme; c.host = host.lowercased()
        if (rawScheme == "https" && c.port == 443) || (rawScheme == "http" && c.port == 80) { c.port = nil }
        c.path = c.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        c.path = "/" + (c.path.isEmpty ? path : c.path + "/" + path)
        guard let url = c.url else { throw CopilotError.message("Invalid analysis service URL.") }
        return url
    }

    /// Returns candidate model-discovery URLs for a preset base URL (OpenAI `/models` plus Ollama `/api/tags`).
    static func modelDiscoveryEndpoints(baseURL: String, service: ReasoningService) throws -> [URL] {
        let allowLocal = service.allowsLocalHTTP
        var urls = [try make(baseURL: baseURL, path: "models", allowInsecureLocal: allowLocal)]
        if service == .ollama, var components = URLComponents(url: urls[0], resolvingAgainstBaseURL: false) {
            components.path = "/api/tags"
            if let tagsURL = components.url { urls.append(tagsURL) }
        }
        return urls
    }
}
