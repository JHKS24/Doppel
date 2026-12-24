import AndroidRelayCore
import Foundation

enum AIProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case claude, gemini, openRouter, openCodeGo, wiro, deepSeek, grok, compatible
    var id: String { rawValue }
    var title: String {
        switch self {
        case .wiro: "Wiro"
        case .deepSeek: "DeepSeek"
        case .grok: "Grok (xAI)"
        case .gemini: "Gemini"
        case .claude: "Claude"
        case .openRouter: "OpenRouter"
        case .openCodeGo: "OpenCode Go"
        case .compatible: L10n.render("OpenAI 호환 API")
        }
    }

    var base: String {
        switch self {
        case .wiro: "https://llm.wiro.ai/v1"
        case .deepSeek: "https://api.deepseek.com"
        case .grok: "https://api.x.ai/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        case .claude: "https://api.anthropic.com/v1"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .openCodeGo: "https://opencode.ai/inference/go"
        case .compatible: ""
        }
    }
}

struct AIConnection: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let provider: AIProvider
    let base: URL
    var model: String
    var wire: AIWire?
    var effort: String?
    var oauth: Bool?
    var project: String?
    var workspace: String?
    var loggedOut: Bool?
    var title: String {
        provider == .compatible ? String(base.absoluteString.dropFirst("https://".count)) : provider.title
    }

    init(
        provider: AIProvider, address: String = "", model: String = "", oauth: Bool = false,
        project: String = "", workspace: String = ""
    ) throws {
        var value = provider == .compatible ? address.trimmingCharacters(in: .whitespacesAndNewlines) : provider.base
        if oauth {
            guard provider.acceptsOAuth else { throw AIServiceError.denied }
            self.oauth = true
            if provider != .openRouter {
                let projectID = project.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !projectID.isEmpty, !projectID.contains(where: \.isNewline) else { throw AIServiceError.project }
                self.project = projectID
                if provider == .claude {
                    let id = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !id.isEmpty, !id.contains("/") && !projectID.contains("/") else {
                        throw AIServiceError.workspace
                    }
                    self.workspace = id
                    value =
                        "https://claude.googleapis.com/v1/projects/\(projectID)/locations/global/workspaces/\(id)/invoke/v1"
                }
            }
        }
        guard let url = URL(string: value), url.scheme?.lowercased() == "https", url.host()?.isEmpty == false,
            url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { throw AIServiceError.address }
        id = UUID()
        self.provider = provider
        base = url
        self.model = model
    }
}

enum AIServiceError: Error, LocalizedError, Equatable {
    case project, workspace, authorization, client, reauthenticate, monthlyLimit
    case address, missingKey, denied, quota, models, missingModel, invalidReply, unavailable, http(Int)
    var errorDescription: String? {
        switch self {
        case .monthlyLimit: L10n.render("이 연결의 월 한도에 도달했어요. API 관리에서 한도를 변경하세요.")
        case .project: L10n.render("Google Cloud 프로젝트 ID를 입력하세요.")
        case .workspace: L10n.render("Claude 워크스페이스 ID를 입력하세요.")
        case .authorization: L10n.render("로그인을 완료하지 못했어요. 다시 시도하세요.")
        case .client: L10n.render("Google 데스크톱 앱용 OAuth 클라이언트 JSON 파일을 선택하세요.")
        case .reauthenticate: L10n.render("로그인이 만료됐어요. API 관리에서 다시 로그인하세요.")
        case .address: L10n.render("인증 정보와 쿼리를 뺀 HTTPS 기본 주소를 입력해 주세요.")
        case .missingKey: L10n.render("API 키를 입력해 주세요.")
        case .denied: L10n.render("API 키나 모델 사용 권한을 확인해 주세요.")
        case .quota: L10n.render("요청 한도나 잔액을 확인해 주세요.")
        case .models: L10n.render("모델 목록을 불러오지 못했어요. 연결과 모델 사용 권한을 확인하세요.")
        case .missingModel: L10n.render("API 관리에서 모델을 선택하세요.")
        case .invalidReply: L10n.render("응답에 표시할 텍스트가 없어요.")
        case .unavailable: L10n.render("API 서버에 연결하지 못했어요.")
        case .http(let status): L10n.render("API 요청을 처리하지 못했어요 (HTTP \(status))")
        }
    }
}

struct AIMessage: Codable, Identifiable, Sendable, Equatable {
    private enum CodingKeys: String, CodingKey { case isUser, text, reference }
    let id = UUID()
    let isUser: Bool
    let text: String
    var reference = ""
}

private final class NoAPIRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct AIServiceClient: Sendable {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoAPIRedirect(), delegateQueue: nil)
    }()
    var exchange: @Sendable (URLRequest) async throws -> (Data, Int) = { request in
        let (body, response) = try await session.data(for: request)
        return (body, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private func perform(_ item: AIConnection, url: URL, key: String, json: Data? = nil, authenticated: Bool = false)
        async throws -> Data
    {
        var request = URLRequest(url: url, timeoutInterval: json == nil ? 30 : 180)
        request.httpMethod = json == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = json
        }
        if !item.provider.publicModels || json != nil || authenticated {
            let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, !token.contains(where: \.isNewline) else { throw AIServiceError.missingKey }
            if item.provider == .claude && !item.isOAuth {
                request.setValue(token, forHTTPHeaderField: "x-api-key")
            } else if item.provider == .gemini && !item.isOAuth {
                request.setValue(token, forHTTPHeaderField: "x-goog-api-key")
            } else {
                request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            }
            if item.route == .messages { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
            if item.isOAuth && item.provider == .gemini {
                request.setValue(item.project, forHTTPHeaderField: "x-goog-user-project")
            }
        }
        let (data, status) = try await exchange(request)
        try Task.checkCancellation()
        switch status {
        case 200..<300: return data
        case 401 where item.isOAuth: throw AIServiceError.reauthenticate
        case 401, 403: throw AIServiceError.denied
        case 402, 429: throw AIServiceError.quota
        case 0: throw AIServiceError.unavailable
        default: throw AIServiceError.http(status)
        }
    }

    func keyRemaining(_ item: AIConnection, key: String) async throws -> Double? {
        guard item.provider == .openRouter else { return nil }
        let data = try await perform(item, url: item.base.appending(path: "key"), key: key, authenticated: true)
        struct Limits: Decodable {
            struct Key: Decodable { let limit_remaining: Double? }
            let data: Key
        }
        return try JSONDecoder().decode(Limits.self, from: data).data.limit_remaining
    }

    func catalogue(for item: AIConnection, key: String) async throws -> [AIModel] {
        let path = item.provider == .openCodeGo ? "v1/models" : item.provider == .grok ? "language-models" : "models"
        var url = item.base.appending(path: path)
        if item.provider == .gemini { url.append(queryItems: [.init(name: "pageSize", value: "1000")]) }
        if item.provider == .claude { url.append(queryItems: [.init(name: "limit", value: "1000")]) }
        return try AIModel.read(await perform(item, url: url, key: key), provider: item.provider)
    }

    func reply(
        to messages: [AIMessage], via item: AIConnection, key: String, instructions: String = "",
        conversationID: UUID? = nil, rate: DoppRate? = nil, usage: (@MainActor @Sendable (DoppUsage) -> Void)? = nil
    ) async throws -> String {
        guard !item.model.isEmpty else { throw AIServiceError.missingModel }
        let conversation = messages.map { ["role": $0.isUser ? "user" : "assistant", "content": $0.text] }
        var url = item.base
        if item.provider == .openCodeGo {
            switch item.route {
            case .messages: url.append(path: "anthropic/v1")
            case .gemini: url.append(path: "google/v1beta")
            default: url.append(path: "openai/v1")
            }
        }
        var payload: [String: Any]
        switch item.route {
        case .messages:
            url.append(path: "messages")
            payload = ["model": item.model, "messages": conversation, "max_tokens": 4096]
            if let effort = item.effort { payload["output_config"] = ["effort": effort] }
        case .gemini:
            let id = item.model.hasPrefix("models/") ? String(item.model.dropFirst(7)) : item.model
            url.append(path: "models")
            url.append(component: id + ":generateContent")
            payload = [
                "contents": messages.map {
                    ["role": $0.isUser ? "user" : "model", "parts": [["text": $0.text]]] as [String: Any]
                }
            ]
            if let effort = item.effort {
                let thinking: [String: Any] =
                    id.hasPrefix("gemini-2.5-")
                    ? ["thinkingBudget": effort == "none" ? 0 : -1] : ["thinkingLevel": effort.uppercased()]
                payload["generationConfig"] = ["thinkingConfig": thinking]
            }
        case .responses:
            url.append(path: "responses")
            payload = ["model": item.model, "input": conversation, "store": false]
            if let effort = item.effort { payload["reasoning"] = ["effort": effort] }
        case .chat:
            url.append(path: "chat/completions")
            payload = ["model": item.model, "messages": conversation]
            if let effort = item.effort {
                if item.provider == .openRouter {
                    payload["reasoning"] = ["effort": effort]
                } else if item.provider == .deepSeek && effort == "none" {
                    payload["thinking"] = ["type": "disabled"]
                } else {
                    payload["reasoning_effort"] = effort
                }
            }
        }
        if !instructions.isEmpty {
            switch item.route {
            case .messages: payload["system"] = instructions
            case .gemini: payload["systemInstruction"] = ["parts": [["text": instructions]]]
            case .responses: payload["instructions"] = instructions
            case .chat: payload["messages"] = [["role": "system", "content": instructions]] + conversation
            }
        }
        if let conversationID {
            let promptID = conversationID.uuidString.lowercased()
            let model = item.model.lowercased()
            switch item.provider {
            case .claude:
                payload["cache_control"] = ["type": "ephemeral"]
            case .openRouter:
                payload["session_id"] = promptID
                if model.hasPrefix("anthropic/") || model.hasPrefix("~anthropic/") {
                    payload["cache_control"] = ["type": "ephemeral"]
                }
            case .grok:
                payload["prompt_cache_key"] = promptID
            case .compatible where item.base.host() == "api.openai.com":
                payload["prompt_cache_key"] = promptID
            case .openCodeGo where item.route == .messages && model.hasPrefix("claude-"):
                payload["cache_control"] = ["type": "ephemeral"]
            default: break
            }
        }
        let started = Date()
        let data = try await perform(
            item, url: url, key: key, json: JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
        typealias Object = [String: Any]
        guard let response = try JSONSerialization.jsonObject(with: data) as? Object else {
            throw AIServiceError.invalidReply
        }
        if let usage {
            let record = DoppUsage(
                response: response, item: item, rate: rate ?? DoppRate.standard(item, at: started), at: started)
            await usage(record)
        }
        let text: String?
        switch item.route {
        case .messages:
            text = (response["content"] as? [Object])?.filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }.joined(separator: "\n")
        case .gemini:
            let content = (response["candidates"] as? [Object])?.first?["content"] as? Object
            text = (content?["parts"] as? [Object])?.filter { $0["thought"] as? Bool != true }
                .compactMap { $0["text"] as? String }.joined()
        case .responses:
            text = (response["output"] as? [Object])?.flatMap { $0["content"] as? [Object] ?? [] }
                .filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined(
                    separator: "\n")
        default:
            let message = (response["choices"] as? [Object])?.first?["message"] as? Object
            text = message?["content"] as? String
        }
        guard let answer = text?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty else {
            throw AIServiceError.invalidReply
        }
        return answer
    }
}
