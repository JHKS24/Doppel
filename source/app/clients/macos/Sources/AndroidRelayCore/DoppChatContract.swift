import Foundation

public struct DoppChatQuery: Codable, Equatable, Sendable {
    public let cursor: UUID?
    public let question: String?
    public let undo: UUID?

    public let offset: Int?

    public init(cursor: UUID? = nil, question: String? = nil, offset: Int? = nil, undo: UUID? = nil) {
        self.cursor = cursor
        self.question = question
        self.undo = undo
        self.offset = offset
    }
    func validate() throws {
        if undo != nil {
            guard cursor != nil, question == nil, (offset ?? 0) == 0 else { throw MacControlErrorCode.invalidRequest }
        }
        if let offset, offset != 0 {
            guard offset > 0, cursor != nil, question == nil else { throw MacControlErrorCode.invalidRequest }
        }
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
    public let needsDecision: Bool?
    public let undo: UUID?
    public init(_ speaker: Speaker, _ text: String, needsDecision: Bool? = nil, undo: UUID? = nil) {
        self.speaker = speaker
        self.text = text
        self.needsDecision = needsDecision
        self.undo = undo
    }
}

public struct DoppChatPage: Codable, Equatable, Sendable {
    public let cursor: UUID
    public let provider: String
    public let working: Bool
    public let lines: [DoppChatLine]?
    public let fragment: Data?
    public let more: Bool?
    public init(
        cursor: UUID, provider: String, working: Bool, lines: [DoppChatLine]?, fragment: Data? = nil, more: Bool? = nil
    ) {
        self.cursor = cursor
        self.provider = provider
        self.working = working
        self.lines = lines
        self.fragment = fragment
        self.more = more
    }
}
