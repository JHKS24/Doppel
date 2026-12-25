import AndroidRelayCore
import Foundation

enum AIWire: String, Codable, Sendable { case chat, responses, messages, gemini }

struct AIModel: Identifiable, Equatable, Sendable {
    let id: String
    let wire: AIWire
    let efforts: [String]
    let reasoningSupported: Bool?
    var inputLimit: Int? = nil
    var rate: DoppRate? = nil

    static func read(_ data: Data, provider: AIProvider) throws -> [Self] {
        typealias Object = [String: Any]
        let object = try JSONSerialization.jsonObject(with: data) as? Object
        let list = (object?["data"] ?? object?["models"]) as? [Object] ?? []
        var seen = Set<String>()
        let result = list.compactMap { entry -> Self? in
            var id = entry["id"] as? String ?? ""
            let caps = entry["capabilities"] as? Object
            let reasoning = (entry["reasoning"] ?? caps?["reasoning"]) as? Object
            var supported = reasoning?["supported"] as? Bool ?? entry["thinking"] as? Bool
            var levels =
                (reasoning?["supported_efforts"] ?? reasoning?["effort"] ?? entry["supported_reasoning_efforts"])
                as? [String] ?? []
            var wire = provider.wire
            switch provider {
            case .openCodeGo:
                guard entry["type"] as? String == "chat" else { return nil }
                let api = entry["api"] as? Object ?? [:]
                if api["chat-completions"] != nil {
                    wire = .chat
                } else if api["responses"] != nil {
                    wire = .responses
                } else if api["messages"] != nil {
                    wire = .messages
                } else if api["generate-content"] != nil {
                    wire = .gemini
                } else {
                    return nil
                }
            case .openRouter:
                if let endpoints = entry["endpoints"] as? [String], !endpoints.contains("/api/v1/chat/completions") {
                    return nil
                }
                if let io = entry["architecture"] as? Object, let out = io["output_modalities"] as? [String],
                    !out.contains("text")
                {
                    return nil
                }
                if reasoning?["mandatory"] as? Bool == true { levels.removeAll { $0 == "none" } }
            case .gemini:
                guard let name = entry["name"] as? String, name.hasPrefix("models/"),
                    (entry["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true
                else { return nil }
                id = String(name.dropFirst(7))
            case .claude:
                if let options = caps?["effort"] as? Object {
                    levels = options.compactMap { k, v in (v as? Object)?["supported"] as? Bool == true ? k : nil }
                    supported = options["supported"] as? Bool
                }
            case .wiro:
                if let endpoints = caps?["endpoints"] as? [String], !endpoints.contains("chat") { return nil }
                supported = (entry["supported_parameters"] as? [String])?.contains("reasoning_effort")
            default: break
            }
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            if levels.isEmpty, supported != false {
                switch provider {
                case .deepSeek:
                    if ["deepseek-flash", "deepseek-v4-pro", "deepseek-v4-flash"].contains(id) {
                        levels = ["none", "low", "high", "max"]
                    }
                case .grok:
                    switch id {
                    case "grok-4.3": levels = ["none", "low", "medium"]
                    case "grok-4.5": levels = ["low", "medium", "high"]
                    case "grok-4.6", "grok-4.7": levels = ["low", "medium", "high", "xhigh"]
                    default: break
                    }
                case .gemini:
                    switch id {
                    case "gemini-4-neon", "gemini-4-hydrogen": levels = ["low", "medium", "high", "xhigh"]
                    case "gemini-4-carbon", "gemini-4-argon", "gemini-3.8-flash", "gemini-3.1-pro-preview":
                        levels = ["low", "medium", "high"]
                    case "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-3-flash-preview":
                        levels = ["minimal", "low", "medium", "high"]
                    case "gemini-3-pro-preview": levels = ["low", "high"]
                    case "gemini-2.5-flash", "gemini-2.5-flash-lite": levels = ["none", "dynamic"]
                    case "gemini-2.5-pro": levels = ["dynamic"]
                    default: break
                    }
                case .wiro where supported == true:
                    if id.hasPrefix("deepseek/") { levels = ["low", "high", "max"] }
                default: break
                }
            }
            let inputLimit =
                entry["inputTokenLimit"] ?? entry["max_input_tokens"] ?? entry["context_length"]
                ?? entry["context_window"] ?? (entry["limit"] as? Object)?["context"]
            let tiers = (entry["x_wiro"] as? Object)?["pricing_tiers"] as? [Object]
            let ordered = ["none", "dynamic", "minimal", "low", "medium", "high", "xhigh", "max"].filter(
                levels.contains)
            return Self(
                id: id, wire: wire, efforts: ordered, reasoningSupported: ordered.isEmpty ? supported : true,
                inputLimit: inputLimit as? Int,
                rate: provider == .openRouter || provider == .wiro
                    ? DoppRate.catalogue(entry["pricing"] as? Object, tiers: tiers) : nil)
        }
        guard !result.isEmpty else { throw AIServiceError.models }
        return result
    }
}

extension AIProvider {
    var wire: AIWire {
        switch self {
        case .claude: .messages
        case .gemini: .gemini
        case .grok: .responses
        default: .chat
        }
    }
    var publicModels: Bool { self == .wiro || self == .openRouter || self == .openCodeGo }
    var checksKey: Bool { self == .openRouter || !publicModels && self != .compatible }
    var acceptsOAuth: Bool { self == .gemini || self == .claude || self == .openRouter }
}

extension AIConnection {
    var isOAuth: Bool { oauth == true }
    var isConnected: Bool { loggedOut != true }
    var route: AIWire { wire ?? provider.wire }
    var loginTitle: String {
        guard isOAuth else { return L10n.render("API 키") }
        return provider == .openRouter ? "OAuth" : "Google OAuth"
    }

    mutating func choose(_ option: AIModel) {
        if option.id != model || !option.efforts.contains(effort ?? "") { effort = nil }
        model = option.id
        wire = option.wire
    }
}
