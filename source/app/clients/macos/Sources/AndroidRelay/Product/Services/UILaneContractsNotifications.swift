import AndroidRelayCore
import Foundation

extension ProductCollections {
    var unseenNotificationCount: Int {
        cachedUnseenNotificationCount + unseenArchivedCount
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
    private static let archiveKey = "ui.notifications.seenArchiveSequences.byDevice"
    private var seenArchive: [String: UInt64]?

    init(defaults: UserDefaults = .standard, deviceID: String? = nil) {
        self.defaults = defaults
        selectDevice(deviceID)
    }

    static func remove(device: String, defaults: UserDefaults) {
        for key in [deviceDefaultsKey, seenKey, archiveKey] {
            guard var devices = defaults.dictionary(forKey: key), devices.removeValue(forKey: device) != nil else {
                continue
            }
            if devices.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(devices, forKey: key) }
        }
    }

    mutating func selectDevice(_ deviceID: String?) {
        self.deviceID = deviceID
        lastViewed = nil
        seen = [:]
        seenArchive = nil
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
        seenArchive = defaults.dictionary(forKey: Self.archiveKey)?[deviceID] as? [String: UInt64]
        seen = (defaults.dictionary(forKey: Self.seenKey)?[deviceID] as? [String: String]) ?? [:]
    }

    private var viewedByDevice: [String: Date] {
        defaults.dictionary(forKey: Self.deviceDefaultsKey)?.compactMapValues { $0 as? Date } ?? [:]
    }

    mutating func markArchiveViewed(_ rows: [ArchivedPhoneNotification]) {
        guard let deviceID else { return }
        var latest = seenArchive ?? [:]
        for row in rows where row.deviceID == deviceID {
            let key = row.sourceProfileID + "/" + row.archiveEpoch
            latest[key] = max(latest[key] ?? 0, UInt64(row.item.sequence) ?? 0)
        }
        seenArchive = latest
        var devices = defaults.dictionary(forKey: Self.archiveKey) ?? [:]
        devices[deviceID] = latest
        defaults.set(devices, forKey: Self.archiveKey)
    }

    mutating func unseenArchivedCount(_ rows: [ArchivedPhoneNotification]) -> Int {
        if seenArchive == nil, let lastViewed, !rows.isEmpty {
            markArchiveViewed(
                rows.filter { row in
                    guard row.item.acknowledged, let source = try? row.snapshot() else { return false }
                    return Double(source.postedAtEpochMilliseconds) <= lastViewed.timeIntervalSince1970 * 1_000
                })
        }
        return rows.count { row in
            let key = row.sourceProfileID + "/" + row.archiveEpoch
            guard row.deviceID == deviceID, let sequence = UInt64(row.item.sequence),
                sequence > (seenArchive?[key] ?? 0), let source = try? row.snapshot()
            else { return false }
            return !NotificationListSnapshot.isRetainedStatus(source.asPosted)
        }
    }

    mutating func markViewed(at date: Date) {
        guard let deviceID else { return }
        if seenArchive == nil { markArchiveViewed([]) }
        var values = viewedByDevice
        lastViewed = max(lastViewed ?? .distantPast, max(values[deviceID] ?? .distantPast, date))
        values[deviceID] = lastViewed
        defaults.set(values, forKey: Self.deviceDefaultsKey)
    }

    mutating func markViewed(
        _ notifications: [AndroidNotificationSnapshot], among inventory: [AndroidNotificationSnapshot] = [],
        at date: Date
    ) {
        markViewed(at: date)
        guard let deviceID else { return }
        let present = Set(inventory.prefix(10_000).map(\.id))
        seen = seen.filter { present.contains($0.key) }
            .merging(notifications.prefix(10_000).map { ($0.id, $0.seenRevision) }, uniquingKeysWith: { _, new in new })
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
