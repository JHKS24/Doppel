import UserNotifications

@MainActor package protocol RelayNotificationCenterClient {
    func authorizationStatus() async -> UNAuthorizationStatus
    func alertsEnabled() async -> Bool
    func requestAuthorization() async -> Bool
    func deliveredRequests() async -> [UNNotificationRequest]
    func pendingNotificationRequests() async -> [UNNotificationRequest]
    func add(_ request: UNNotificationRequest) async throws
    func removeDeliveredNotifications(withIdentifiers identifiers: [String])
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
    func removeAllPendingNotificationRequests()
    func removeAllDeliveredNotifications()
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
    func setDelegate(_ delegate: any UNUserNotificationCenterDelegate)
}

extension RelayNotificationCenterClient {
    func alertsEnabled() async -> Bool { true }
}

@MainActor final class SystemRelayNotificationCenter: RelayNotificationCenterClient {
    private let center = UNUserNotificationCenter.current()
    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }
    func alertsEnabled() async -> Bool { await center.notificationSettings().alertSetting == .enabled }
    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) == true
    }
    func deliveredRequests() async -> [UNNotificationRequest] { await center.deliveredNotifications().map(\.request) }
    func pendingNotificationRequests() async -> [UNNotificationRequest] { await center.pendingNotificationRequests() }
    func add(_ request: UNNotificationRequest) async throws { try await center.add(request) }
    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
    func removeAllPendingNotificationRequests() { center.removeAllPendingNotificationRequests() }
    func removeAllDeliveredNotifications() { center.removeAllDeliveredNotifications() }
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        center.setNotificationCategories(categories)
    }
    func setDelegate(_ delegate: any UNUserNotificationCenterDelegate) { center.delegate = delegate }
}
