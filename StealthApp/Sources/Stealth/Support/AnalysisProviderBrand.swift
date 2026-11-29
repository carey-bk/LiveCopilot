import SwiftUI

extension ReasoningService {
    var brandName: String {
        switch self {
        case .sharedOpenAI, .separateOpenAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Google Gemini"
        case .deepSeek: return "DeepSeek"
        case .qwen: return "Qwen"
        case .glm: return "GLM"
        case .kimi: return "Kimi"
        case .volcengine: return "Volcengine Ark"
        case .openRouter: return "OpenRouter"
        case .groq: return "Groq"
        case .cerebras: return "Cerebras"
        case .siliconFlow: return "SiliconFlow"
        case .ollama: return "Ollama"
        case .compatible: return "OpenAI-compatible"
        }
    }
    var logoResource: String? {
        switch self {
        case .sharedOpenAI, .separateOpenAI: return "OpenAI-Logomark.svg"
        case .anthropic: return "ProviderLogos/Anthropic.svg"
        case .gemini: return "ProviderLogos/Gemini.svg"
        case .deepSeek: return "ProviderLogos/DeepSeek.svg"
        case .qwen: return "ProviderLogos/Qwen.png"
        case .glm: return "ProviderLogos/GLM.png"
        case .kimi: return "ProviderLogos/Kimi.ico"
        case .volcengine: return "ProviderLogos/Volcengine.svg"
        case .openRouter: return "ProviderLogos/OpenRouter.svg"
        case .groq: return "ProviderLogos/Groq.svg"
        case .cerebras: return "ProviderLogos/Cerebras.svg"
        case .siliconFlow: return "ProviderLogos/SiliconFlow.svg"
        case .ollama: return "ProviderLogos/Ollama.svg"
        case .compatible: return nil
        }
    }
}

struct AnalysisProviderLogo: View {
    let service: ReasoningService
    var size: CGFloat = 24
    private static let images: [ReasoningService: NSImage] = Dictionary(uniqueKeysWithValues: ReasoningService.allCases.compactMap { service in
        guard let resource = service.logoResource,
              let url = Bundle.main.resourceURL?.appendingPathComponent(resource),
              let image = NSImage(contentsOf: url) else { return nil }
        return (service, image)
    })
    var body: some View {
        Group {
            if let image = Self.images[service] { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "network").resizable().scaledToFit().foregroundStyle(.secondary) }
        }.frame(width: size, height: size).padding(size / 5)
            .background(.white, in: RoundedRectangle(cornerRadius: size / 3))
            .accessibilityHidden(true)
    }
}

struct AnalysisProviderBrand: View {
    let service: ReasoningService
    let model: String
    var compact = false
    var body: some View {
        HStack(spacing: compact ? 6 : 12) {
            AnalysisProviderLogo(service: service, size: compact ? 18 : 32)
            if compact {
                Text(service.brandName).font(.caption).foregroundStyle(.secondary).help(model)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(service.brandName).font(.title3.weight(.semibold))
                    Text(model).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(model)
                }
            }
        }.accessibilityElement(children: .combine).accessibilityIdentifier("onboarding-practice-provider")
    }
}
