import Foundation

public struct ContentSyncPolicy: Codable, Equatable, Sendable {
    public static let capability = "contentSyncSettingsV1"
    public let revision: String
    public let automaticContentSync: Bool
    public let allowCellularContentSync: Bool
    public let allowMeteredContentSync: Bool
    public init(
        revision: String, automaticContentSync: Bool, allowCellularContentSync: Bool, allowMeteredContentSync: Bool
    ) throws {
        self.revision = revision
        self.automaticContentSync = automaticContentSync
        self.allowCellularContentSync = allowCellularContentSync
        self.allowMeteredContentSync = allowMeteredContentSync
        try validate()
    }
    public func validate() throws {
        guard let value = Int64(revision), value >= 0, String(value) == revision else { throw V2Error.invalid }
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decode(String.self, forKey: .revision)
        automaticContentSync = try c.decode(Bool.self, forKey: .automaticContentSync)
        allowCellularContentSync = try c.decode(Bool.self, forKey: .allowCellularContentSync)
        allowMeteredContentSync = try c.decode(Bool.self, forKey: .allowMeteredContentSync)
        try validate()
    }
}
public struct ContentSyncSettingsReply: Codable, Sendable {
    public let applied: Bool
    public let policy: ContentSyncPolicy
    public init(applied: Bool, policy: ContentSyncPolicy) {
        self.applied = applied
        self.policy = policy
    }
}
public enum ContentSyncField: String, Codable, CaseIterable, Sendable {
    case automaticContentSync, allowCellularContentSync, allowMeteredContentSync
    public func value(in policy: ContentSyncPolicy) -> Bool {
        switch self {
        case .automaticContentSync: policy.automaticContentSync
        case .allowCellularContentSync: policy.allowCellularContentSync
        case .allowMeteredContentSync: policy.allowMeteredContentSync
        }
    }
}
public enum AutomaticContentReadIntent {
    public static let actions: Set<String> = [
        "threads", "messages", "search", "contacts", "messageContacts", "calls", "notifications",
        "notificationDetail", "recent", "recentThumbnail", "recentThumbnails", "photos", "files", "apps", "icon",
        "icons", "contactProfile",
    ]
    public static let downloadActions: Set<String> = [
        "recent", "recentThumbnail", "recentThumbnails", "photos", "files", "icon", "icons",
    ]
    public static func parameters(_ parameters: [String: String], action: String, automatic: Bool, supported: Bool)
        -> [String: String]
    {
        var result = parameters
        result.removeValue(forKey: "automaticContentRead")
        if automatic, supported, actions.contains(action) { result["automaticContentRead"] = "true" }
        return result
    }
}

public enum ProductNetworkKind: String, Codable, Sendable {
    case wifi, ethernet, cellular, vpn, none, unknown
}
