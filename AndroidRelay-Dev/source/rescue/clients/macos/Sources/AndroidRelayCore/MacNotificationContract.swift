import Foundation

public enum MacNotificationContract {
    public static let capability = "macNotificationsV1"
    public static let namespace = "localStatus"
}
public struct MacNotificationOwner: Equatable, Sendable {
    public let principal: String
    public let session: String
    public let route: String
    public init(principal: String, session: String, route: String) {
        self.principal = principal
        self.session = session
        self.route = route
    }
}
public struct MacNotificationInput: Codable, Equatable, Sendable {
    public enum Operation: String, Codable, Sendable { case list, dismiss }
    public let operation: Operation
    public let id: String?, revision: String?, source: String?
    public init(operation: Operation, id: String? = nil, revision: String? = nil, source: String? = nil) {
        self.operation = operation
        self.id = id
        self.revision = revision
        self.source = source
    }
    private enum CodingKeys: String, CodingKey { case operation, id, revision, source }
    public init(from decoder: Decoder) throws {
        try notificationFields(decoder, ["operation", "id", "revision", "source"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            operation: try c.decode(Operation.self, forKey: .operation),
            id: try c.decodeIfPresent(String.self, forKey: .id),
            revision: try c.decodeIfPresent(String.self, forKey: .revision),
            source: try c.decodeIfPresent(String.self, forKey: .source))
        try validate()
    }
    public func validate() throws {
        switch operation {
        case .list: guard id == nil, revision == nil, source == nil else { throw MacControlErrorCode.invalidRequest }
        case .dismiss:
            guard let id, UUID(uuidString: id) != nil, let revision, UUID(uuidString: revision) != nil,
                source == MacNotificationContract.namespace
            else { throw MacControlErrorCode.invalidRequest }
        }
    }
}
private struct NotificationField: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
private func notificationFields(_ decoder: Decoder, _ allowed: Set<String>) throws {
    guard
        try decoder.container(keyedBy: NotificationField.self).allKeys.allSatisfy({ allowed.contains($0.stringValue) })
    else { throw MacControlErrorCode.invalidRequest }
}
public struct MacNotificationRow: Codable, Equatable, Sendable {
    public let id: String, revision: String, source: String, title: String
    public let body: String?
    public let createdAtEpochMilliseconds: Int64
    public let previewHidden: Bool
    private enum CodingKeys: String, CodingKey {
        case id, revision, source, title, body, createdAtEpochMilliseconds, previewHidden
    }
    public init(from decoder: Decoder) throws {
        try notificationFields(
            decoder, ["id", "revision", "source", "title", "body", "createdAtEpochMilliseconds", "previewHidden"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id), revision: try c.decode(String.self, forKey: .revision),
            source: try c.decode(String.self, forKey: .source), title: try c.decode(String.self, forKey: .title),
            body: try c.decodeIfPresent(String.self, forKey: .body),
            createdAtEpochMilliseconds: try c.decode(Int64.self, forKey: .createdAtEpochMilliseconds),
            previewHidden: try c.decode(Bool.self, forKey: .previewHidden))
        try validate()
    }
    public init(
        id: String, revision: String, source: String = MacNotificationContract.namespace, title: String,
        body: String? = nil,
        createdAtEpochMilliseconds: Int64, previewHidden: Bool
    ) {
        self.id = id
        self.revision = revision
        self.source = source
        self.title = title
        self.body = body
        self.createdAtEpochMilliseconds = createdAtEpochMilliseconds
        self.previewHidden = previewHidden
    }
    public func validate() throws {
        guard UUID(uuidString: id) != nil, UUID(uuidString: revision) != nil,
            source == MacNotificationContract.namespace,
            !title.isEmpty, title.utf8.count <= 64, (body?.utf8.count ?? 0) <= 128, createdAtEpochMilliseconds >= 0,
            !previewHidden || body == nil
        else { throw MacControlErrorCode.invalidRequest }
    }
}
public struct MacNotificationSnapshot: Codable, Equatable, Sendable {
    public let rows: [MacNotificationRow]
    public let hasMore: Bool, locked: Bool
    public let dismissedID: String?
    private enum CodingKeys: String, CodingKey { case rows, hasMore, locked, dismissedID }
    public init(from decoder: Decoder) throws {
        try notificationFields(decoder, ["rows", "hasMore", "locked", "dismissedID"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            rows: try c.decode([MacNotificationRow].self, forKey: .rows),
            hasMore: try c.decode(Bool.self, forKey: .hasMore),
            locked: try c.decode(Bool.self, forKey: .locked),
            dismissedID: try c.decodeIfPresent(String.self, forKey: .dismissedID))
        try validate()
    }
    public init(rows: [MacNotificationRow], hasMore: Bool = false, locked: Bool = false, dismissedID: String? = nil) {
        self.rows = rows
        self.hasMore = hasMore
        self.locked = locked
        self.dismissedID = dismissedID
    }
    public func validate() throws {
        guard Set(rows.map(\.id)).count == rows.count,
            dismissedID == nil || (UUID(uuidString: dismissedID!) != nil && !rows.contains { $0.id == dismissedID })
        else { throw MacControlErrorCode.invalidRequest }
        try rows.forEach { try $0.validate() }
        guard !locked || rows.allSatisfy({ $0.previewHidden && $0.body == nil }) else {
            throw MacControlErrorCode.invalidRequest
        }
    }
}
