import CryptoKit
import Foundation

public struct NotificationReconciliation: Sendable {
    public let removed: Set<String>
    public let added: [AndroidNotificationSnapshot]
    public let updated: [AndroidNotificationSnapshot]

    public init(current: [AndroidNotificationSnapshot], newIDs: Set<String>, delivered: [String: String]) {
        let ids = Set(current.map(\.id))
        removed = Set(delivered.keys).subtracting(ids)
        added = current.filter { newIDs.contains($0.id) && delivered[$0.id] == nil }
        updated = current.filter {
            delivered[$0.id] != nil
                && delivered[$0.id] != Self.fingerprint($0)
        }
    }

    public static func fingerprint(_ value: AndroidNotificationSnapshot) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let fields =
            value.isContinuousStatus
            ? value.fieldsV2.flatMap {
                try? V2NotificationFields(
                    visibility: $0.visibility, localOnly: $0.localOnly, groupKey: $0.groupKey,
                    groupSummary: $0.groupSummary, alertOnce: $0.alertOnce, logicalRevision: $0.logicalRevision,
                    imageStatus: $0.imageStatus)
            } : value.fieldsV2
        let presentation = AndroidNotificationSnapshot(
            id: value.id, packageName: value.packageName,
            appName: value.appName, title: value.isContinuousStatus ? "" : value.title,
            body: value.isContinuousStatus ? "" : value.body, postedAtEpochMilliseconds: 0,
            isClearable: value.isClearable, actions: value.actions,
            isOngoing: value.isOngoing, usesChronometer: value.usesChronometer, canDismiss: value.canDismiss,
            canDismissAll: value.canDismissAll,
            fieldsV2: fields, groupAlertBehavior: value.groupAlertBehavior, sourceProfileID: value.sourceProfileID,
            sourceIsCurrentProfile: value.sourceIsCurrentProfile)
        let bytes = (try? encoder.encode(presentation)) ?? Data()
        return "v3:" + V2Bytes.hex(Data(SHA256.hash(data: bytes)))
    }
}

public struct NotificationSnapshotOrder: Sendable {
    private var session: String?
    private var sequence: UInt64 = 0
    private var retiredSessions: [String] = []
    public init() {}
    public mutating func accepts(_ response: AndroidNotificationSnapshotResponse) -> Bool {
        guard let source = response.sourceSession, let next = response.sequence else {
            return session == nil
        }
        guard !source.isEmpty, source.count <= 80, !retiredSessions.contains(source) else { return false }
        if session != source {
            if let session { retiredSessions.append(session) }
            retiredSessions = Array(retiredSessions.suffix(16))
            session = source
            sequence = next
            return true
        }
        guard next > sequence else { return false }
        sequence = next
        return true
    }
}
