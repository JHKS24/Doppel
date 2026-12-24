import CryptoKit
import Foundation

public enum NotificationRetentionContract {
    public static let capability = "notificationRetentionV1"
    public static let maximumRecords = 10_000
    public static let actions: Set<String> = [
        "notificationProfileGet", "notificationPolicyGet", "notificationPolicySet",
        "notificationRetainedList", "notificationRetainedAck", "notificationRetainedDelete",
    ]
    public static func hash(_ payload: String) -> String {
        V2Bytes.hex(Data(SHA256.hash(data: Data(payload.utf8))))
    }
    public static func decimal(_ value: String) -> Bool {
        value == "0"
            || (value.first.map { $0 >= "1" && $0 <= "9" } == true && value.allSatisfy { $0 >= "0" && $0 <= "9" }
                && UInt64(value) != nil)
    }
    public static func uuid(_ value: String) -> Bool { UUID(uuidString: value)?.uuidString.lowercased() == value }
}
public struct NotificationRetentionProfile: Codable, Equatable, Sendable {
    public struct Profile: Codable, Equatable, Sendable {
        public let sourceProfileID: String
        public let serialNumber: String?
        public let userID: String?
        public let isCurrent: Bool
    }
    public let type: String
    public let version: Int
    public let currentProfile: Profile?
    public let supportedModes: [String]
    public let listenerReady: Bool
    public let storageReady: Bool
    public let storageState: String
    public let archiveEpoch: String?
    public let archiveRevision: String
    public let archiveSequence: String
    public let retainedCount: Int
    public let unacknowledgedCount: Int
    public let receiverReadySupported: Bool
    public func validate() throws {
        guard type == "notificationRetentionProfile", version == 1,
            NotificationRetentionContract.decimal(archiveRevision),
            NotificationRetentionContract.decimal(archiveSequence),
            (0...NotificationRetentionContract.maximumRecords).contains(retainedCount),
            (0...retainedCount).contains(unacknowledgedCount),
            archiveEpoch.map(NotificationRetentionContract.uuid) ?? !storageReady
        else { throw V2Error.invalid }
        if let p = currentProfile {
            guard p.isCurrent, p.sourceProfileID != "current", !p.sourceProfileID.isEmpty,
                p.sourceProfileID.utf8.count <= 128
            else { throw V2Error.invalid }
        }
    }
}
public struct NotificationRetentionPolicy: Codable, Equatable, Sendable {
    public let type: String
    public let version: Int
    public let sourceProfileID: String
    public let packageName: String
    public let mode: String
    public let revision: String
    public let activationID: String?
    public let armed: Bool
    public let effectiveState: String
    public let reason: String?
    public let receiverLeaseRemainingMs: Int64
    public func validate(profile: String, package: String) throws {
        guard type == "notificationRetentionPolicy", version == 1, sourceProfileID == profile, packageName == package,
            AndroidPackageName.isNotificationSource(package), ["both", "phoneOnly", "macOnly"].contains(mode),
            NotificationRetentionContract.decimal(revision),
            activationID.map(NotificationRetentionContract.uuid) ?? true,
            !armed || (mode == "macOnly" && activationID != nil),
            ["active", "disabled", "blocked"].contains(effectiveState)
        else { throw V2Error.invalid }
    }
}
public struct NotificationRetentionPage: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public let retainedID: String
        public let recordRevision: String
        public let sequence: String
        public let sourceEpoch: String
        public let logicalRevision: String
        public let payloadJSON: String
        public let contentSHA256: String
        public let retainedAtMs: Int64
        public let suppressionState: String
        public let acknowledged: Bool
        public let actionState: String
        public let actions: [V2JSONValue]
        public func snapshot() throws -> AndroidNotificationSnapshot {
            guard NotificationRetentionContract.uuid(retainedID), recordRevision == "1",
                NotificationRetentionContract.decimal(sequence), sequence != "0",
                NotificationRetentionContract.decimal(logicalRevision),
                sourceEpoch.count == 32, sourceEpoch.allSatisfy({ "0123456789abcdef".contains($0) }),
                payloadJSON.utf8.count <= 32 * 1024, contentSHA256 == NotificationRetentionContract.hash(payloadJSON),
                ["pending", "suppressed", "alreadyAbsent", "notClearable", "stale", "failed"].contains(
                    suppressionState),
                actionState == "unavailable", actions.isEmpty
            else { throw V2Error.invalid }
            let row = try JSONDecoder().decode(AndroidNotificationSnapshot.self, from: Data(payloadJSON.utf8))
            try row.fieldsV2?.validate()
            guard AndroidPackageName.isNotificationSource(row.packageName), row.actions?.isEmpty == true,
                row.canDismiss == false,
                row.canDismissAll == false, row.hasExpandedContent == false
            else { throw V2Error.invalid }
            return row
        }
    }
    public let type: String
    public let version: Int
    public let sourceProfileID: String
    public let archiveEpoch: String
    public let archiveRevision: String
    public let archiveSequence: String
    public let complete: Bool
    public let nextCursor: String?
    public let items: [Item]
    @discardableResult public func validate(profile: String, epoch: String) throws -> [AndroidNotificationSnapshot] {
        guard type == "notificationRetentionPage", version == 1, sourceProfileID == profile,
            archiveEpoch == epoch, NotificationRetentionContract.uuid(epoch),
            NotificationRetentionContract.decimal(archiveRevision),
            NotificationRetentionContract.decimal(archiveSequence),
            items.count <= 50, complete == (nextCursor == nil), (nextCursor?.utf8.count ?? 0) <= 256,
            Set(items.map(\.retainedID)).count == items.count
        else { throw V2Error.invalid }
        var sequence: UInt64 = 0
        return try items.map { item in
            let row = try item.snapshot()
            guard row.sourceProfileID == profile, row.sourceIsCurrentProfile == true,
                let next = UInt64(item.sequence), next > sequence, next <= UInt64(archiveSequence)!
            else { throw V2Error.invalid }
            sequence = next
            return row
        }
    }
}
public struct NotificationRetentionReceipt: Codable, Equatable, Sendable {
    public let type: String
    public let retainedID: String
    public let recordRevision: String
    public let state: String
    public func validate(id: String, state: String) throws {
        guard type == "notificationRetentionReceipt", retainedID == id, recordRevision == "1", self.state == state
        else { throw V2Error.invalid }
    }
}
