import Foundation

public struct DoppChatQuery: Codable, Equatable, Sendable {
    public let cursor: UUID?
    public let question: String?

    public init(cursor: UUID? = nil, question: String? = nil) {
        self.cursor = cursor
        self.question = question
    }
    func validate() throws {
        if let question {
            guard cursor != nil, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                question.utf8.count <= 16_384
            else { throw MacControlErrorCode.invalidRequest }
        }
    }
}

public struct DoppChatLine: Codable, Equatable, Sendable {
    public enum Speaker: String, Codable, Sendable { case user, assistant, status, summary }
    public let speaker: Speaker
    public let text: String
    public init(_ speaker: Speaker, _ text: String) {
        self.speaker = speaker
        self.text = text
    }
}

public struct DoppChatPage: Codable, Equatable, Sendable {
    public let cursor: UUID
    public let provider: String
    public let working: Bool
    public let lines: [DoppChatLine]?
    public init(cursor: UUID, provider: String, working: Bool, lines: [DoppChatLine]?) {
        self.cursor = cursor
        self.provider = provider
        self.working = working
        self.lines = lines
    }
}
