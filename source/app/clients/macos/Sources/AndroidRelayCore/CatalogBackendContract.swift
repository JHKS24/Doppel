import Foundation

public enum CatalogWireRequest {
    public static func parameters(_ request: ProductRequest, requestID: String, capabilities: Set<String>) throws
        -> [String: V2JSONValue]?
    {
        guard let encoded = request.parameters["catalogPage"] else { return nil }
        guard request.action == "recent", capabilities.contains("pagedLists") else { throw V2Error.capabilityRequired }
        let original = try V2JSON.decode(V2PageRequest.self, from: Data(encoded.utf8))
        guard [.photos, .files].contains(original.domain), original.query["kind"] == .string(original.domain.rawValue)
        else { throw V2Error.invalid }
        let page = try V2PageRequest(
            requestID: requestID, domain: original.domain, query: original.query,
            cursor: original.cursor, budgetBytes: original.budgetBytes)
        return try JSONDecoder().decode([String: V2JSONValue].self, from: V2JSON.encode(page))
    }
}

public struct CatalogPageSequence: Sendable {
    public private(set) var cursor: String?
    public private(set) var snapshot: String?
    public private(set) var byteCount = 0
    private var observation: V2Observation?
    private var seen = Set<String>()
    private var complete = false
    public let retainedSnapshot: String?
    public init(retaining snapshot: String? = nil) { retainedSnapshot = snapshot }
    public mutating func append(_ page: V2Page, domain: V2Domain) throws {
        guard !complete, page.observation.domain == domain else { throw V2Error.invalid }
        if let snapshot { guard snapshot == page.snapshotID else { throw V2Error.sourceChanged } }
        if let previous = observation {
            guard previous.sourceEpoch == page.observation.sourceEpoch, previous.sequence == page.observation.sequence
            else { throw V2Error.sourceChanged }
        }
        if let next = page.nextCursor { guard seen.insert(next).inserted else { throw V2Error.invalid } }
        let bytes = try JSONEncoder().encode(page.items).count
        guard byteCount + bytes <= 32 * 1024 * 1024 else { throw V2Error.size }
        byteCount += bytes
        snapshot = page.snapshotID
        observation = page.observation
        cursor = page.nextCursor
        complete = page.complete
    }
}
