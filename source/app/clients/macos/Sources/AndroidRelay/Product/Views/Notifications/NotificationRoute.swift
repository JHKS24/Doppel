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
        guard let thread = matchingThread(title: notification.title, threads: threads) else { return nil }
        if let incoming = thread.newestIncomingAtEpochMilliseconds {
            return abs(incoming - notification.postedAtEpochMilliseconds) <= providerMatchMilliseconds ? thread.id : nil
        }
        let body = notification.body.trimmingCharacters(in: .whitespacesAndNewlines)
        return !body.isEmpty && thread.lastMessage.trimmingCharacters(in: .whitespacesAndNewlines) == body
            ? thread.id : nil
    }

    static func readTarget(
        for thread: AndroidMessageThread, in threads: [AndroidMessageThread],
        notifications: [AndroidNotificationSnapshot]
    ) -> AndroidNotificationSnapshot? {
        guard thread.unreadCount > 0, let incoming = thread.newestIncomingAtEpochMilliseconds,
            thread.fieldsV2?.group != true, thread.participantsResolved != false
        else { return nil }
        let body = thread.lastMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        var candidate: AndroidNotificationSnapshot?
        for item in notifications
        where item.readAction != nil && isMessagesApp(item) && !item.isSeparateProfileSource
            && item.fieldsV2?.groupSummary != true && item.isOngoing != true
            && abs(item.postedAtEpochMilliseconds - incoming) <= providerMatchMilliseconds
            && item.body.trimmingCharacters(in: .whitespacesAndNewlines) == body
            && matchingThread(title: item.title, threads: threads)?.id == thread.id
        {
            guard candidate == nil else { return nil }
            candidate = item
        }
        return candidate
    }

    private static func matchingThread(title: String, threads: [AndroidMessageThread]) -> AndroidMessageThread? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        if let number = PhoneRecipient.validated(title) {
            let aliases = PhoneNumberFormatting.koreanLookupAliases(number)
            let matches = threads.filter { thread in
                guard let address = PhoneRecipient.validated(thread.address) else { return false }
                if address == number { return true }
                guard let identity = thread.phoneNumberIdentity else { return aliases.contains(address) }
                let verified = PhoneRecipient.comparisonKey(
                    address, identity: identity, countryISO: identity.countryISO)
                return verified == number || (identity.countryISO == "KR" && aliases.contains(verified))
            }
            return matches.count == 1 ? matches[0] : nil
        }
        let matches = threads.filter {
            !$0.displayName.isEmpty
                && $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                    .localizedCaseInsensitiveCompare(title) == .orderedSame
        }
        return matches.count == 1 ? matches[0] : nil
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
