import Foundation

public enum NotificationPreviewPolicy: String, Codable, Sendable {
    case phoneDefault, showContent, hideContent
    public func permitsFullContent(visibility: V2Visibility?) -> Bool {
        switch self {
        case .showContent: true
        case .phoneDefault: visibility == .public
        case .hideContent: false
        }
    }
}
public enum NotificationListenerState: String, Codable, Sendable {
    case connected, disconnected, recovering, accessDenied, disabled, readFailed
}
public enum NotificationGroupAlert: String, Codable, Sendable { case all, summary, children }

extension AndroidNotificationSnapshot {
    public func permitsFullContentPreview(_ policy: NotificationPreviewPolicy) -> Bool {
        policy.permitsFullContent(visibility: fieldsV2?.visibility)
    }
    public func preview(_ policy: NotificationPreviewPolicy = .phoneDefault) -> AndroidNotificationSnapshot {
        let source = fieldsV2
        let full = permitsFullContentPreview(policy)
        let safe = policy == .phoneDefault && source?.visibility == .private ? source?.publicVersion : nil
        return AndroidNotificationSnapshot(
            id: id, packageName: packageName, appName: appName,
            title: full ? title : safe.flatMap { $0.title.isEmpty ? nil : $0.title } ?? appName,
            body: full ? body : safe?.body ?? "",
            postedAtEpochMilliseconds: postedAtEpochMilliseconds, isClearable: isClearable,
            actions: full ? actions : actions?.filter { $0.kind != "action" },
            isOngoing: isOngoing, usesChronometer: usesChronometer, canDismiss: canDismiss,
            canDismissAll: canDismissAll, hasExpandedContent: hasExpandedContent, fieldsV2: fieldsV2,
            groupAlertBehavior: groupAlertBehavior, sourceProfileID: sourceProfileID,
            sourceIsCurrentProfile: sourceIsCurrentProfile, sourceProfileKind: sourceProfileKind,
            category: category, hasMessages: hasMessages, appPart: appPart, hasMediaSession: hasMediaSession,
            hiddenByAndroid: hiddenByAndroid,
            contentHidden: contentHidden, ownReply: full ? ownReply : nil, incomingRevision: incomingRevision)
    }
    public var seenRevision: String {
        fieldsV2.map { incomingRevision ?? $0.logicalRevision } ?? NotificationReconciliation.fingerprint(self)
    }
    public func onlyRepliesFollow(_ revision: String) -> Bool {
        guard let current = fieldsV2?.logicalRevision else { return false }
        if revision == current { return true }
        guard let since = incomingRevision.flatMap(Int64.init), let now = Int64(current), let value = Int64(revision)
        else { return false }
        return value >= since && value <= now
    }
    public var groupingIdentity: String? {
        fieldsV2?.groupKey.map { packageName + "/" + (sourceProfileID.map { $0 + "/" } ?? "") + $0 }
    }
    public var sourceAllowsAlert: Bool {
        if fieldsV2?.groupSummary == true { return groupAlertBehavior != .children }
        return groupAlertBehavior != .summary
    }
    public static func withoutRedundantSummaries(_ values: [Self]) -> [Self] {
        let children = Set(values.filter { $0.fieldsV2?.groupSummary == false }.compactMap(\.groupingIdentity))
        return values.filter {
            $0.fieldsV2?.localOnly != true
                && !($0.fieldsV2?.groupSummary == true && $0.groupingIdentity.map(children.contains) == true)
        }
    }
}

extension AndroidNotificationSnapshotResponse {
    public var isComplete: Bool { complete ?? (notifications.count < 200) }
    public func ordered(_ observation: V2Observation?) -> Self {
        guard let observation else { return self }
        return .init(
            permissionGranted: permissionGranted, notifications: notifications,
            sourceSession: observation.sourceEpoch, sequence: UInt64(observation.sequence),
            complete: complete, pagingAvailable: pagingAvailable, listenerHealth: listenerHealth,
            observation: observation)
    }
}

public struct NotificationPageAssembly: Sendable {
    private var first: V2Page?
    private var rows: [AndroidNotificationSnapshot] = []
    private var ids = Set<String>()
    private var cursors = Set<String>()
    private var bytes = 0
    public var byteCount: Int { bytes }
    public init() {}
    public mutating func append(_ page: V2Page) throws -> AndroidNotificationSnapshotResponse? {
        try page.validate()
        guard page.observation.domain == .notifications, page.observation.delivery == .live else {
            throw V2Error.invalid
        }
        if let first {
            guard first.snapshotID == page.snapshotID, first.observation.sourceEpoch == page.observation.sourceEpoch,
                first.observation.sequence == page.observation.sequence
            else { throw V2Error.sourceChanged }
        } else {
            first = page
        }
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for item in page.items {
            let data = try encoder.encode(item)
            bytes += data.count
            guard bytes <= 32 * 1024 * 1024, rows.count < 10_000 else { throw V2Error.size }
            let row = try decoder.decode(AndroidNotificationSnapshot.self, from: data)
            try row.fieldsV2?.validate()
            guard row.fieldsV2 != nil, row.fieldsV2?.localOnly == false, ids.insert(row.id).inserted else {
                throw V2Error.invalid
            }
            rows.append(row)
        }
        if let cursor = page.nextCursor, !cursors.insert(cursor).inserted { throw V2Error.invalid }
        guard page.complete else { return nil }
        return AndroidNotificationSnapshotResponse(
            permissionGranted: true, notifications: rows,
            complete: true, pagingAvailable: true, listenerHealth: .connected
        ).ordered(page.observation)
    }
}

public enum NotificationWireRequest {
    public static func parameters(_ request: ProductRequest, requestID: String, capabilities: Set<String>) throws
        -> [String: V2JSONValue]?
    {
        if NotificationRetentionContract.actions.contains(request.action) {
            guard capabilities.isSuperset(of: [NotificationRetentionContract.capability, "notificationFieldsV2"]) else {
                throw V2Error.capabilityRequired
            }
            return request.parameters.mapValues { V2JSONValue.string($0) }
        }
        if request.action == "notificationDetail", let flag = request.parameters["allowSensitiveContent"] {
            guard flag == "true" || flag == "false" else { throw V2Error.invalid }
            var parameters = request.parameters.mapValues { V2JSONValue.string($0) }
            parameters["allowSensitiveContent"] = .bool(flag == "true")
            return parameters
        }
        if request.action == "notificationClearAll", let encoded = request.parameters["body"] {
            guard capabilities.contains("notificationFieldsV2"), let data = encoded.data(using: .utf8) else {
                throw V2Error.capabilityRequired
            }
            let clear = try V2JSON.decode(V2ClearAllRequest.self, from: data)
            guard clear.requestID == request.parameters["requestID"] else { throw V2Error.invalid }
            var parameters = request.parameters.mapValues { V2JSONValue.string($0) }
            parameters["body"] = try JSONDecoder().decode(V2JSONValue.self, from: V2JSON.encode(clear))
            return parameters
        }
        guard let encoded = request.parameters["notificationPage"] else { return nil }
        guard request.action == "notifications", capabilities.contains("pagedLists"),
            capabilities.contains("notificationFieldsV2"), let data = encoded.data(using: .utf8)
        else { throw V2Error.capabilityRequired }
        let original = try V2JSON.decode(V2PageRequest.self, from: data)
        let page = try V2PageRequest(
            requestID: requestID, domain: .notifications, query: original.query,
            cursor: original.cursor, budgetBytes: original.budgetBytes)
        return try JSONDecoder().decode([String: V2JSONValue].self, from: V2JSON.encode(page))
    }
}
