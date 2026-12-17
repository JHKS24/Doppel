import AndroidRelayCore
import Foundation

extension ProductCollections {
    var unseenNotificationCount: Int {
        cachedUnseenNotificationCount
    }
}

struct NotificationViewingState {
    static let defaultsKey = "ui.notifications.lastViewed"
    static let deviceDefaultsKey = "ui.notifications.lastViewed.byDevice"
    private let defaults: UserDefaults
    private(set) var deviceID: String?
    private(set) var lastViewed: Date?
    private var seen: [String: String] = [:]
    private static let seenKey = "ui.notifications.seenRevisions.byDevice"

    init(defaults: UserDefaults = .standard, deviceID: String? = nil) {
        self.defaults = defaults
        selectDevice(deviceID)
    }

    mutating func selectDevice(_ deviceID: String?) {
        self.deviceID = deviceID
        lastViewed = nil
        seen = [:]
        guard let deviceID else { return }
        var values = viewedByDevice
        if let legacy = defaults.object(forKey: Self.defaultsKey) as? Date {
            if values[deviceID] == nil {
                values[deviceID] = legacy
                defaults.set(values, forKey: Self.deviceDefaultsKey)
            }
            defaults.removeObject(forKey: Self.defaultsKey)
        }
        lastViewed = values[deviceID]
        seen = (defaults.dictionary(forKey: Self.seenKey)?[deviceID] as? [String: String]) ?? [:]
    }

    private var viewedByDevice: [String: Date] {
        defaults.dictionary(forKey: Self.deviceDefaultsKey)?.compactMapValues { $0 as? Date } ?? [:]
    }

    mutating func markViewed(at date: Date) {
        guard let deviceID else { return }
        var values = viewedByDevice
        lastViewed = max(lastViewed ?? .distantPast, max(values[deviceID] ?? .distantPast, date))
        values[deviceID] = lastViewed
        defaults.set(values, forKey: Self.deviceDefaultsKey)
    }

    mutating func markViewed(_ notifications: [AndroidNotificationSnapshot], at date: Date) {
        markViewed(at: date)
        guard let deviceID else { return }
        seen = Dictionary(
            notifications.prefix(10_000).map { ($0.id, $0.seenRevision) }, uniquingKeysWith: { _, new in new })
        var devices = defaults.dictionary(forKey: Self.seenKey) ?? [:]
        devices[deviceID] = seen
        defaults.set(devices, forKey: Self.seenKey)
    }

    func unseenCount(_ notifications: [AndroidNotificationSnapshot]) -> Int {
        notifications.filter { !NotificationListSnapshot.isRetainedStatus($0) && seen[$0.id] != $0.seenRevision }.count
    }

    static func unseenCount(_ notifications: [AndroidNotificationSnapshot], lastViewed: Date?) -> Int {
        let cutoff = (lastViewed ?? .distantPast).timeIntervalSince1970 * 1_000
        return notifications.reduce(0) { count, item in
            count
                + (!NotificationListSnapshot.isRetainedStatus(item)
                    && Double(item.postedAtEpochMilliseconds) > cutoff ? 1 : 0)
        }
    }
}
