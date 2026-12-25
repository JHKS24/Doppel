import AndroidRelayCore
import Foundation
import UserNotifications

struct MacLocalNotification: Equatable, Sendable {
    let id: String, title: String, body: String
    let createdAt: Int64
    enum Kind: Equatable, Sendable { case ownStatus, visibleBanner }
    let kind: Kind
    let canDismiss: Bool
    init(id: String, title: String, body: String, createdAt: Int64, kind: Kind = .ownStatus, canDismiss: Bool = true) {
        self.id = id
        self.title = title
        self.body = body
        self.createdAt = createdAt
        self.kind = kind
        self.canDismiss = canDismiss
    }
}
@MainActor protocol MacNotificationSourceReading: Sendable {
    func read() async throws -> [MacLocalNotification]
    func dismiss(_ expected: MacLocalNotification, authorized: @escaping @Sendable () -> Bool) async throws
}

extension MacNotificationSourceReading {
    func confirmRemoval(stillVisible: () async throws -> Bool) async throws {
        guard try await stillVisible() else { return }
        try await Task.sleep(for: .milliseconds(200))
        if try await stillVisible() { throw MacControlErrorCode.executionFailed }
    }
}

@MainActor final class OwnAppMacNotificationSource: MacNotificationSourceReading {
    static let prefix = "android-relay-status-"
    static let origin = "mac-local-status-v1"
    private var center: (any RelayNotificationCenterClient)?
    init(center: any RelayNotificationCenterClient) { self.center = center }
    nonisolated init() {}
    private func approvedCenter() throws -> any RelayNotificationCenterClient {
        if let center { return center }
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else {
            throw MacControlErrorCode.unsupported
        }
        let value = SystemRelayNotificationCenter()
        center = value
        return value
    }
    func read() async throws -> [MacLocalNotification] {
        let center = try approvedCenter()
        let status = await center.authorizationStatus()
        guard status == .authorized || status == .provisional else { throw MacControlErrorCode.permissionDenied }
        return await center.deliveredRequests().compactMap(Self.local).sorted {
            $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt
        }.prefix(128).map { $0 }
    }
    func dismiss(_ expected: MacLocalNotification, authorized: @escaping @Sendable () -> Bool) async throws {
        let center = try approvedCenter()
        guard authorized() else { throw MacControlErrorCode.stale }
        let before = try await read()
        guard before.contains(expected), authorized() else { throw MacControlErrorCode.stale }
        center.removeDeliveredNotifications(withIdentifiers: [Self.prefix + expected.id])
        try await confirmRemoval {
            let after = await center.deliveredRequests()
            guard authorized() else { throw MacControlErrorCode.stale }
            let permission = await center.authorizationStatus()
            guard permission == .authorized || permission == .provisional else {
                throw MacControlErrorCode.permissionDenied
            }
            guard authorized() else { throw MacControlErrorCode.stale }
            return after.contains { $0.identifier == Self.prefix + expected.id }
        }
    }
    private static func local(_ request: UNNotificationRequest) -> MacLocalNotification? {
        let content = request.content
        let info = content.userInfo
        guard request.identifier.hasPrefix(prefix), info["relayOrigin"] as? String == origin,
            info["androidCategory"] == nil, info["deviceID"] == nil, info["androidNotificationID"] == nil,
            content.categoryIdentifier.isEmpty
        else { return nil }
        let id = String(request.identifier.dropFirst(prefix.count))
        guard UUID(uuidString: id) != nil, info["macSubmissionID"] as? String == id,
            let date = info["macCreatedAtMilliseconds"] as? Int64, date >= 0,
            content.title.utf8.count <= 8192, content.body.utf8.count <= 8192
        else { return nil }
        return .init(id: id, title: content.title, body: content.body, createdAt: date)
    }
}
