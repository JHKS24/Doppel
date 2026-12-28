import AndroidRelayCore
import Foundation

enum NotificationRoute: Equatable {
    case messages(threadID: String?)
    case calls
    case phoneApp(packageName: String)

    static func resolve(
        _ notification: AndroidNotificationSnapshot,
        threads: [AndroidMessageThread] = []
    ) -> NotificationRoute {
        let package = notification.packageName.lowercased()
        if dialerPackages.contains(package), notification.isOngoing != true,
            [notification.title, notification.body].contains(where: {
                $0.localizedCaseInsensitiveContains("부재중") || $0.localizedCaseInsensitiveContains("missed call")
            })
        {
            return .calls
        }
        if smsPackages.contains(package), !notification.isSeparateProfileSource,
            let thread = associatedThread(notification, threads: threads)
        {
            return .messages(threadID: thread)
        }
        return .phoneApp(packageName: notification.packageName)
    }

    var opensOnMac: Bool { if case .phoneApp = self { false } else { true } }

    static func isMessagesApp(_ notification: AndroidNotificationSnapshot) -> Bool {
        smsPackages.contains(notification.packageName.lowercased())
    }

    static func messagingApps(_ applications: [AndroidApplication]) -> [AndroidApplication] {
        applications.filter { smsPackages.contains($0.packageName) }
    }

    static let smsPackages: Set<String> = [
        "com.samsung.android.messaging", "com.google.android.apps.messaging", "com.android.mms",
    ]
    private static let dialerPackages: Set<String> = [
        "com.samsung.android.dialer", "com.google.android.dialer", "com.android.dialer", "com.android.server.telecom",
    ]

    static let providerMatchMilliseconds: Int64 = 60_000

    private static func associatedThread(_ notification: AndroidNotificationSnapshot, threads: [AndroidMessageThread])
        -> String?
    {
        let body = notification.body.trimmingCharacters(in: .whitespacesAndNewlines)
        func sameText(_ thread: AndroidMessageThread) -> Bool {
            !body.isEmpty && thread.lastMessage.trimmingCharacters(in: .whitespacesAndNewlines) == body
        }
        let named =
            notification.title == notification.appName
            ? [] : matchingThreads(title: notification.title, threads: threads)
        let candidates = named.filter { thread in
            guard let incoming = thread.newestIncomingAtEpochMilliseconds else { return sameText(thread) }
            return abs(incoming - notification.postedAtEpochMilliseconds) <= providerMatchMilliseconds
                && (named.count == 1
                    || ((thread.newestOutgoingAtEpochMilliseconds ?? 0) <= incoming && sameText(thread)))
        }
        return candidates.count == 1 ? candidates[0].id : nil
    }

    static func readTargets(
        in threads: [AndroidMessageThread],
        notifications: [AndroidNotificationSnapshot]
    ) -> [String: [AndroidNotificationSnapshot]] {
        var targets: [String: [AndroidNotificationSnapshot]] = [:]
        for item in notifications
        where item.readAction != nil && isMessagesApp(item) && !item.isSeparateProfileSource
            && item.title != item.appName
        {
            var people = matchingThreads(title: item.title, threads: threads)
            if people.count > 1 {
                let body = item.body.trimmingCharacters(in: .whitespacesAndNewlines)
                people = people.filter {
                    (!body.isEmpty && $0.lastMessage.trimmingCharacters(in: .whitespacesAndNewlines) == body)
                        || $0.newestIncomingAtEpochMilliseconds.map {
                            abs($0 - item.postedAtEpochMilliseconds) <= providerMatchMilliseconds
                        } == true
                }
            }
            guard people.count == 1, let thread = people.first else { continue }
            if let incoming = thread.newestIncomingAtEpochMilliseconds,
                item.postedAtEpochMilliseconds - incoming > providerMatchMilliseconds
            {
                continue
            }
            targets[thread.id, default: []].append(item)
        }
        return targets
    }

    static func messageSender(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+\([1-9][0-9]*\)$"#, with: "", options: .regularExpression)
    }

    private static func matchingThreads(title: String, threads: [AndroidMessageThread]) -> [AndroidMessageThread] {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return [] }
        let sender = messageSender(title)
        if let number = PhoneRecipient.validated(sender) {
            let aliases = PhoneNumberFormatting.koreanLookupAliases(number)
            return threads.filter { thread in
                guard let address = PhoneRecipient.validated(thread.address) else { return false }
                if address == number { return true }
                guard let identity = thread.phoneNumberIdentity else { return aliases.contains(address) }
                let verified = PhoneRecipient.comparisonKey(
                    address, identity: identity, countryISO: identity.countryISO)
                return verified == number || (identity.countryISO == "KR" && aliases.contains(verified))
            }
        }
        return threads.filter {
            let name = $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.localizedCaseInsensitiveCompare(sender) == .orderedSame
                || (title != sender && name.localizedCaseInsensitiveCompare(title) == .orderedSame)
        }
    }

}

extension ProductRoot {
    func openNotificationTarget(_ notification: AndroidNotificationSnapshot) {
        guard let current = collections.notifications.first(where: { $0.id == notification.id }) else { return }
        guard
            collections.notificationActionsAllowed
                || NotificationRoute.resolve(current, threads: phone.threads).opensOnMac
        else { return collections.refuseNotificationAction() }
        openNotificationTarget(current, contentAlreadyOpened: false)
    }

    func openNotificationOnPhone(_ notification: AndroidNotificationSnapshot) {
        guard let current = collections.notifications.first(where: { $0.id == notification.id }) else { return }
        guard collections.notificationActionsAllowed else { return collections.refuseNotificationAction() }
        if current.openAction != nil {
            collections.openNotification(current, preferPhone: true)
        } else if !current.isSeparateProfileSource {
            openApp(packageName: current.packageName, displayName: current.appName)
        }
    }

    func openNotificationTarget(packageName: String, appName: String, target: String) {
        guard service.status?.deviceID == target else { return }
        guard let notification = collections.openedNotificationTarget,
            !collections.openedNotificationPrefersPhone
        else {
            openApp(packageName: packageName, displayName: appName, activateApplication: false)
            return
        }
        openNotificationTarget(notification, contentAlreadyOpened: true)
    }

    private func openNotificationTarget(_ notification: AndroidNotificationSnapshot, contentAlreadyOpened: Bool) {
        let route = NotificationRoute.resolve(notification, threads: phone.threads)
        if case .phoneApp = route, NotificationRoute.isMessagesApp(notification), service.isConnected {
            let target = service.status?.deviceID
            Task {
                await phone.readThreads()
                guard service.status?.deviceID == target else { return }
                open(
                    NotificationRoute.resolve(notification, threads: phone.threads), notification,
                    contentAlreadyOpened: contentAlreadyOpened)
            }
            return
        }
        open(route, notification, contentAlreadyOpened: contentAlreadyOpened)
    }

    private func open(
        _ route: NotificationRoute, _ notification: AndroidNotificationSnapshot, contentAlreadyOpened: Bool
    ) {
        switch route {
        case .messages(let threadID):
            showMainSection(.messages)
            let target = service.status?.deviceID
            if let threadID {
                Task {
                    guard service.status?.deviceID == target else { return }
                    await phone.select(threadID)
                }
            }
        case .calls:
            showMainSection(.calls)
        case .phoneApp(let package):
            if contentAlreadyOpened {
                openApp(packageName: package, displayName: notification.appName, activateApplication: false)
            } else {
                openNotificationOnPhone(notification)
            }
        }
    }

}
