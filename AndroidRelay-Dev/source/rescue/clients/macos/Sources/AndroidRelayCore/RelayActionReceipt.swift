import Foundation

public struct RelayActionReceipt: Decodable, Sendable {
    public enum State: String, Decodable, Sendable {
        case inFlight = "in_flight", replyAvailable = "reply_available", unknown
    }
    public let requestID: String
    public let action: String
    public let state: State
    public let reply: V2ProductReply?
    public func decodeReply<T: Decodable>(_ type: T.Type) throws -> T? {
        guard let result = reply?.result else { return nil }
        return try JSONDecoder().decode(type, from: JSONEncoder().encode(result))
    }
}

public enum ActionReceiptResult: Codable, Equatable, Sendable {
    public enum Failure: Codable, Equatable, Sendable { case remote(V2ErrorCode), rejected }
    case confirmed, failed(Failure), unknown, unavailable
}
