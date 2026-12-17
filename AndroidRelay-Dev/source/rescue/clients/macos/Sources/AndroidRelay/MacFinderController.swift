import AndroidRelayCore
import Foundation
@preconcurrency import UserNotifications

enum MacFindPreferences {
    static let enabledKey = "macFindEnabled"
    static let soundEnabledKey = "macFindSoundEnabled"
    static func enabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }
    static func soundEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: soundEnabledKey) as? Bool ?? true
    }
}
protocol MacFindNotificationAdapter: Sendable {
    func availability() async -> (authorized: Bool, soundEnabled: Bool, incomingCall: Bool)
    func post(identifier: String, session: String, token: String, sound: Bool) async throws
    func remove(identifier: String) async
    func removeStale() async
}
extension MacFindNotificationAdapter { func removeStale() async {} }
struct SystemMacFindNotifications: MacFindNotificationAdapter {
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return nil }
        return UNUserNotificationCenter.current()
    }
    func availability() async -> (authorized: Bool, soundEnabled: Bool, incomingCall: Bool) {
        guard let center else { return (false, false, false) }
        let settings = await center.notificationSettings()
        let authorized = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        let incoming = await center.deliveredNotifications().contains {
            $0.request.content.categoryIdentifier == "ANDROID_RELAY_INCOMING_CALL"
        }
        return (authorized, settings.soundSetting == .enabled, incoming)
    }
    func post(identifier: String, session: String, token: String, sound: Bool) async throws {
        guard let center else { throw MacControlHardwareError.permissionDenied }
        let content = UNMutableNotificationContent()
        content.title = L10n.render("여기 Mac이 있어요")
        content.body = L10n.render("폰에서 Mac 찾기를 요청했어요")
        content.categoryIdentifier = MacFinderController.category
        content.userInfo = ["macFindSession": session, "macFindToken": token, "macFindAudible": sound]
        if sound { content.sound = .default }
        try await center.add(.init(identifier: identifier, content: content, trigger: nil))
    }
    func removeStale() async {
        guard let center else { return }
        let delivered = await center.deliveredNotifications().filter {
            $0.request.content.categoryIdentifier == MacFinderController.category
        }.map { $0.request.identifier }
        let pending = await center.pendingNotificationRequests().filter {
            $0.content.categoryIdentifier == MacFinderController.category
        }.map(\.identifier)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
        center.removePendingNotificationRequests(withIdentifiers: pending)
    }
    func remove(identifier: String) async {
        guard let center else { return }
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }
}
actor MacFinderController {
    static let shared = MacFinderController()
    static let category = "ANDROID_RELAY_FIND_MAC"
    static let stopAction = "ANDROID_RELAY_STOP_FIND_MAC"
    private struct Owner: Equatable, Sendable {
        let principal: String
        let token: String
    }
    private struct Active {
        let owner: Owner
        let session: String
        let deadline: TimeInterval
        var admitted: Bool
    }
    private let notifications: any MacFindNotificationAdapter
    private let enabled: @Sendable () -> Bool
    private let soundEnabled: @Sendable () -> Bool
    private let now: @Sendable () -> TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var active: Active?
    private var timer: Task<Void, Never>?
    private var startupCleanup: Task<Void, Never>?
    private var seen: [(Owner, TimeInterval)] = []
    init(
        notifications: any MacFindNotificationAdapter = SystemMacFindNotifications(),
        enabled: @escaping @Sendable () -> Bool = { MacFindPreferences.enabled() },
        soundEnabled: @escaping @Sendable () -> Bool = { MacFindPreferences.soundEnabled() },
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.notifications = notifications
        self.enabled = enabled
        self.soundEnabled = soundEnabled
        self.now = now
        self.sleep = sleep
        startupCleanup = Task { await notifications.removeStale() }
    }
    func state(principal: String? = nil) -> MacControlState {
        let live = active.flatMap {
            $0.admitted && now() < $0.deadline && (principal == nil || $0.owner.principal == principal) ? $0 : nil
        }
        return .init(
            findMacSupported: true, findMacEnabled: enabled(), findMacActive: live != nil,
            findMacToken: live?.owner.token)
    }
    private func identifier(_ owner: Owner) -> String {
        "android-relay-find-mac." + owner.principal + "." + owner.token
    }
    private func remember(_ owner: Owner) {
        seen.removeAll { now() - $0.1 >= 120 || $0.0 == owner }
        seen.append((owner, now()))
        if seen.count > 64 { seen.removeFirst(seen.count - 64) }
    }
    func start(session: String, token: String) async throws -> MacControlState {
        try await start(principal: session, session: session, token: token)
    }
    func start(principal: String, session: String, token: String, authorized: @escaping @Sendable () -> Bool = { true })
        async throws -> MacControlState
    {
        guard authorized() else { throw MacControlErrorCode.stale }
        if startupCleanup == nil {
            let notifications = self.notifications
            startupCleanup = Task { await notifications.removeStale() }
        }
        await startupCleanup?.value
        if let old = active, now() >= old.deadline { await expire(old.owner) }
        guard authorized() else { throw MacControlErrorCode.stale }
        guard !principal.isEmpty, enabled() else { throw MacControlHardwareError.permissionDenied }
        let owner = Owner(principal: principal, token: token)
        seen.removeAll { now() - $0.1 >= 120 }
        if seen.contains(where: { $0.0 == owner }) { return state(principal: principal) }
        guard active == nil else { throw MacControlErrorCode.stale }
        active = .init(owner: owner, session: session, deadline: now() + 30, admitted: false)
        let availability = await notifications.availability()
        guard active?.owner == owner else { return state(principal: principal) }
        guard authorized() else {
            active = nil
            throw MacControlErrorCode.stale
        }
        guard enabled(), availability.authorized else {
            active = nil
            throw MacControlHardwareError.permissionDenied
        }
        let audible = soundEnabled() && availability.soundEnabled && !availability.incomingCall
        remember(owner)
        do {
            try await notifications.post(identifier: identifier(owner), session: session, token: token, sound: audible)
        } catch {
            if active?.owner == owner { active = nil }
            await notifications.remove(identifier: identifier(owner))
            throw MacControlHardwareError.executionFailed
        }
        guard active?.owner == owner, enabled(), authorized(), now() < (active?.deadline ?? 0) else {
            if active?.owner == owner { active = nil }
            await notifications.remove(identifier: identifier(owner))
            return state(principal: principal)
        }
        active?.admitted = true
        timer?.cancel()
        let delay = max(0, (active?.deadline ?? now()) - now())
        let sleep = self.sleep
        timer = Task { [weak self] in
            do {
                try Task.checkCancellation()
                try await sleep(delay)
            } catch { return }
            await self?.expire(owner)
        }
        return state(principal: principal)
    }
    func stop(session: String, token: String) async -> MacControlState {
        let principal =
            active.flatMap { $0.session == session && $0.owner.token == token ? $0.owner.principal : nil } ?? session
        return await stop(principal: principal, session: session, token: token)
    }
    func stop(principal: String, session: String, token: String) async -> MacControlState {
        let owner = Owner(principal: principal, token: token)
        remember(owner)
        if active?.owner == owner {
            active = nil
            timer?.cancel()
            timer = nil
        }
        await notifications.remove(identifier: identifier(owner))
        return state(principal: principal)
    }
    func retire(principal: String) async {
        guard let current = active, current.owner.principal == principal else { return }
        active = nil
        timer?.cancel()
        timer = nil
        await notifications.remove(identifier: identifier(current.owner))
    }
    private func expire(_ owner: Owner) async {
        guard active?.owner == owner, now() >= (active?.deadline ?? .infinity) else { return }
        active = nil
        timer = nil
        await notifications.remove(identifier: identifier(owner))
    }
}
