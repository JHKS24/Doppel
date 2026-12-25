import Foundation

public struct MessageSizeFailure: Error, Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        case appAttachment, appMessage, appBody, carrierAttachment, carrierMessage, unknownRemote
    }
    public let source: Source
    public let maximum: Int64?
    public let actual: Int64?
    public let subscriptionID: Int64?
    public let known: Bool?
    public init(
        source: Source, maximum: Int64? = nil, actual: Int64? = nil,
        subscriptionID: Int64? = nil, known: Bool? = nil
    ) {
        self.source = source
        self.maximum = maximum
        self.actual = actual
        self.subscriptionID = subscriptionID
        self.known = known
    }
}

public struct MessageSendReceipt: Decodable, Sendable {
    public let id: String
    public let state: String
    public let actualSubscriptionID: Int64?
    public let providerID: String?
    public let partsTotal: Int64?
    public let partsSent: Int64?
    public let partsDelivered: Int64?
    public let sizeFailure: MessageSizeFailure?
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if try c.decodeIfPresent(String.self, forKey: .type) == "messageReceipt" {
            let receipt = try V2MessageReceipt(from: decoder)
            id = receipt.requestID
            state = receipt.state.rawValue
            actualSubscriptionID = receipt.actualSubscriptionID
            providerID = receipt.providerID
            partsTotal = receipt.partsTotal
            partsSent = receipt.partsSent
            partsDelivered = receipt.partsDelivered
            sizeFailure = try c.decodeIfPresent(MessageSizeFailure.self, forKey: .sizeFailure)
            if let sizeFailure {
                guard receipt.state == .failed, (receipt.partsSent ?? 0) == 0,
                    let maximum = sizeFailure.maximum, maximum > 0,
                    let actual = sizeFailure.actual, actual > maximum
                else { throw V2Error.invalid }
                switch sizeFailure.source {
                case .carrierAttachment, .carrierMessage:
                    guard let sim = sizeFailure.subscriptionID, sim >= 0, sizeFailure.known != nil else {
                        throw V2Error.invalid
                    }
                case .unknownRemote: throw V2Error.invalid
                default: break
                }
            }
        } else {
            id = try c.decode(String.self, forKey: .id)
            state = try c.decode(String.self, forKey: .state)
            actualSubscriptionID = nil
            providerID = nil
            partsTotal = nil
            partsSent = nil
            partsDelivered = nil
            sizeFailure = nil
        }
    }
    private enum CodingKeys: String, CodingKey { case type, id, state, sizeFailure }
}

public enum MessageReplyAvailability: String, Codable, Sendable {
    case allowed, groupUnsupported, participantsUnknown, latestConversationRequired
}

public enum MessageWireRequest {
    public static func parameters(_ request: ProductRequest, requestID: String, capabilities: Set<String>) throws
        -> [String: V2JSONValue]?
    {
        guard let encoded = request.parameters["messagePage"] else { return nil }
        guard ["threads", "messages", "search"].contains(request.action), capabilities.contains("pagedLists"),
            capabilities.contains("messageFieldsV2")
        else { throw V2Error.capabilityRequired }
        let original = try V2JSON.decode(V2PageRequest.self, from: Data(encoded.utf8))
        guard original.domain == .messages else { throw V2Error.invalid }
        let page = try V2PageRequest(
            requestID: requestID, domain: .messages, query: original.query,
            cursor: original.cursor, budgetBytes: original.budgetBytes)
        return try JSONDecoder().decode([String: V2JSONValue].self, from: V2JSON.encode(page))
    }
}

public struct MessagePageAssembly: Sendable {
    public private(set) var items: [[String: V2JSONValue]] = []
    public private(set) var byteCount = 0
    private var snapshot: String?
    private var observation: V2Observation?
    private var cursors = Set<String>()
    private var finished = false
    public init() {}
    public mutating func append(_ page: V2Page) throws {
        guard !finished, page.observation.domain == .messages else { throw V2Error.invalid }
        if let snapshot, snapshot != page.snapshotID { throw V2Error.invalid }
        if let previous = observation {
            guard previous.sourceEpoch == page.observation.sourceEpoch, previous.sequence == page.observation.sequence
            else { throw V2Error.invalid }
        }
        if let cursor = page.nextCursor, !cursors.insert(cursor).inserted { throw V2Error.invalid }
        byteCount += try JSONEncoder().encode(page.items).count
        guard byteCount <= 32 * 1024 * 1024 else { throw V2Error.size }
        snapshot = page.snapshotID
        observation = page.observation
        items.append(contentsOf: page.items)
        finished = page.complete
    }
}
