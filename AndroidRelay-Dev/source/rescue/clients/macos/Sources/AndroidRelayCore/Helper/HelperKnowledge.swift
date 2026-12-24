import Foundation

public struct HelperKnowledgeEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
}

public struct HelperKnowledge: Sendable {
    public let entries: [HelperKnowledgeEntry]
    public let document: String
    public init(data: Data) throws {
        let value = try HelperJSON.decode(data)
        guard let rows = value["entries"].array else { throw HelperError.invalid }
        entries = try rows.map { try $0.decoded(HelperKnowledgeEntry.self) }
        document = String(decoding: data, as: UTF8.self)
    }
    public func entry(_ id: String) -> HelperKnowledgeEntry? { entries.first { $0.id == id } }
    public func entries(for ids: [String]) -> [HelperKnowledgeEntry] { ids.compactMap(entry) }
}

public struct HelperWebSource: Codable, Sendable, Equatable {
    public let url: String
    public let title: String
    public let startIndex: Int64?
    public let endIndex: Int64?
    public init(url: String, title: String, startIndex: Int64? = nil, endIndex: Int64? = nil) {
        self.url = url
        self.title = title
        self.startIndex = startIndex
        self.endIndex = endIndex
    }
    enum CodingKeys: String, CodingKey { case url, title, startIndex = "start_index", endIndex = "end_index" }
    public var json: HelperJSON {
        var value = HelperJSON.object(["url": .string(url), "title": .string(title)])
        if let startIndex { value = value.setting("start_index", .int(startIndex)) }
        if let endIndex { value = value.setting("end_index", .int(endIndex)) }
        return value
    }
    public static func citation(_ value: HelperJSON) -> Self? {
        guard value["type"].string == "url_citation", let url = value["url"].string,
            let title = value["title"].string
        else { return nil }
        return .init(url: url, title: title, startIndex: value["start_index"].int, endIndex: value["end_index"].int)
    }
}

public struct HelperAnswerReferences: Sendable, Equatable {
    public let knowledgeIDs: [String]
    public let webSources: [HelperWebSource]
    public init(answer: HelperJSON) {
        knowledgeIDs = answer["knowledge_ids"].array?.compactMap(\.string) ?? []
        webSources = answer["web_sources"].array?.compactMap { try? $0.decoded(HelperWebSource.self) } ?? []
    }
    public static func enriched(_ answer: HelperJSON, from terminal: HelperJSON) -> HelperJSON {
        answer.setting("knowledge_ids", answer["knowledge_ids"] == .null ? .array([]) : answer["knowledge_ids"])
            .setting("web_sources", .array(HelperHostedWebSearch.sources(in: terminal).map(\.json)))
    }
}

public struct HelperWebSearchPrice: Codable, Sendable, Equatable {
    public let toolType: String
    public let callUSD: String
    public let searchContentTokens: String
    public let estimatedCallsPerRequest: Int64
    public let estimatedContentTokensPerCall: Int64
    public let source: String
    public let asOfUtc: String
}

public enum HelperHostedWebSearch {
    public static let tool: HelperJSON = .object(["type": .string("web_search")])
    public static let rejectionReason = "webSearchRejected"
    public static let rejectionMessage = "OpenAI가 웹 검색 요청을 받지 않아 질문을 마치지 못했어요. 도우미 설정의 ‘웹 검색’을 끄고 다시 물어봐 주세요."
    public static func enabled(in request: HelperJSON) -> Bool {
        request["tool_choice"].string != "none"
            && (request["tools"].array ?? []).contains { $0["type"].string == "web_search" }
    }
    public static func rejected(status: Int, error: HelperJSON, request: HelperJSON) -> Bool {
        guard [400, 403].contains(status), enabled(in: request) else { return false }
        let detail = error["error"]
        let code = (detail["code"].string ?? "").lowercased()
        let param = detail["param"].string ?? ""
        let message = (detail["message"].string ?? "").lowercased()
        let tools = request["tools"].array ?? []
        let indexedSearch: Bool
        if param.range(of: #"^tools(?:\[\d+\]|\.\d+)(?:\.type)?$"#, options: .regularExpression) != nil,
            let index = Int(
                param.replacingOccurrences(of: "[", with: ".").replacingOccurrences(of: "]", with: "").split(
                    separator: ".")[1]), tools.indices.contains(index)
        {
            indexedSearch = tools[index]["type"].string == "web_search"
        } else {
            indexedSearch = false
        }
        let namedSearch =
            message.range(of: #"\bweb[_ -]search\b"#, options: .regularExpression) != nil || code == "web_search"
            || code.hasPrefix("web_search_") || param == "web_search" || param.hasPrefix("web_search.")
        guard indexedSearch || namedSearch else { return false }
        let rejectionCode =
            [
                "unsupported_tool", "unsupported_tool_type", "unsupported_parameter", "unsupported_value",
                "subscription_sharing_unsupported_capability", "subscription_sharing_route_not_supported",
                "permission_denied", "access_denied", "forbidden", "policy_violation",
            ].contains(code)
            || (code.hasPrefix("web_search_")
                && ["unsupported", "not_supported", "not_allowed", "disabled", "forbidden", "denied"].contains {
                    code.contains($0)
                })
        return rejectionCode
            || [
                "not supported", "unsupported", "not allowed", "not permitted", "not available", "not enabled",
                "disabled", "disallowed", "blocked", "denied", "does not support", "do not support", "cannot be used",
                "can't be used", "do not have access", "not authorized",
            ].contains { message.contains($0) }
    }
    public static func rejectionTerminal(code: HelperError) -> HelperJSON {
        let refusal = HelperJSON.object(["type": .string("refusal"), "refusal": .string(rejectionMessage)])
        let message = HelperJSON.object([
            "type": .string("message"), "role": .string("assistant"), "content": .array([refusal]),
        ])
        return .object([
            "status": .string("failed"), "reason": .string(rejectionReason),
            "error": .object(["code": .string(code.rawValue)]), "output": .array([message]),
        ])
    }
    public static func calls(in terminal: HelperJSON) -> Int64 {
        if let billed = terminal["tool_usage"]["web_search"]["num_requests"].int, billed >= 0 { return billed }
        if let observed = terminal["web_search_calls"].int, observed >= 0 { return observed }
        let items = (terminal["output"].array ?? []).filter {
            $0["type"].string == "web_search_call" && $0["action"]["type"].string == "search"
        }
        let ids = Set(items.compactMap { $0["id"].string })
        let count = Int64(ids.count + items.filter { $0["id"].string == nil }.count)
        return count
    }
    public static func sources(in terminal: HelperJSON) -> [HelperWebSource] {
        var sources = (terminal["web_sources"].array ?? []).compactMap { try? $0.decoded(HelperWebSource.self) }
        for part in (terminal["output"].array ?? []).flatMap({ $0["content"].array ?? [] })
        where part["type"].string == "output_text" {
            for source in (part["annotations"].array ?? []).compactMap(HelperWebSource.citation)
            where !sources.contains(source) { sources.append(source) }
        }
        return sources
    }
}
