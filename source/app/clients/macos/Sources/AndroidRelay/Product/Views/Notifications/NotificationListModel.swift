import AndroidRelayCore
import Foundation

extension AndroidNotificationSnapshot {
    var isInProgress: Bool { isOngoing == true || usesChronometer == true }
}

struct NotificationAppGroup: Identifiable, Equatable {
    let packageName: String
    let appName: String
    let items: [AndroidNotificationSnapshot]
    let clearableCount: Int
    let stacked: Bool
    let profileID: String?
    var id: String { profileID.map { packageName + "/" + $0 } ?? packageName }

    init(
        packageName: String, appName: String, profileID: String? = nil, items: [AndroidNotificationSnapshot],
        stacked: Bool? = nil
    ) {
        self.packageName = packageName
        self.appName = appName
        self.profileID = profileID
        self.items = items
        self.stacked = stacked ?? (items.count > 1)
        clearableCount = items.reduce(0) { $0 + (NotificationListSnapshot.isRetainedStatus($1) ? 0 : 1) }
    }

    func shown(expanded: Bool, answering: Set<String>) -> [AndroidNotificationSnapshot] {
        guard stacked, !expanded, let first = items.first else { return items }
        return [first] + items.dropFirst().filter { answering.contains($0.id) }
    }
}

enum NotificationListMode: String, CaseIterable {
    case grouped, chronological
}

struct NotificationClearTargets {
    let device: String
    let rows: [AndroidNotificationSnapshot]
    let hiddenCount: Int

    init?(
        _ snapshot: NotificationListSnapshot, device: String?, mode: NotificationListMode, expanded: Set<String>,
        answering: Set<String> = []
    ) {
        guard let device else { return nil }
        self.device = device
        rows = Self.visible(snapshot, mode: mode, expanded: expanded, answering: answering)
        guard !rows.isEmpty else { return nil }
        hiddenCount = Self.hiddenCount(snapshot, mode: mode, expanded: expanded, answering: answering)
    }

    static func visible(
        _ snapshot: NotificationListSnapshot, mode: NotificationListMode,
        expanded: Set<String>, answering: Set<String> = []
    ) -> [AndroidNotificationSnapshot] {
        guard mode == .grouped else { return snapshot.recent.filter { !NotificationListSnapshot.isRetainedStatus($0) } }
        let shown = Set(
            snapshot.groups.flatMap { $0.shown(expanded: expanded.contains($0.id), answering: answering) }.map(\.id))
        return snapshot.recent.filter { shown.contains($0.id) && !NotificationListSnapshot.isRetainedStatus($0) }
    }

    static func hiddenCount(
        _ snapshot: NotificationListSnapshot, mode: NotificationListMode, expanded: Set<String>,
        answering: Set<String> = []
    ) -> Int {
        guard mode == .grouped else { return 0 }
        return snapshot.groups.reduce(0) { $0 + $1.clearableCount }
            - visible(snapshot, mode: mode, expanded: expanded, answering: answering).count
    }
}

struct NotificationListOrder: Equatable {
    let rows: [String]
    let groups: [String]
    let stacked: Set<String>

    init(_ snapshot: NotificationListSnapshot) {
        rows = snapshot.chronological.map(\.id)
        groups = snapshot.groups.map(\.id)
        stacked = Set(snapshot.groups.filter(\.stacked).map(\.id))
    }
}

struct NotificationListSnapshot: Equatable {
    let chronological: [AndroidNotificationSnapshot]
    let inProgress: [AndroidNotificationSnapshot]
    let recent: [AndroidNotificationSnapshot]
    let groups: [NotificationAppGroup]
    private let badgeTimes: [Int64]
    var isEmpty: Bool { chronological.isEmpty }

    init(_ notifications: [AndroidNotificationSnapshot], search: String = "") {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = (query.isEmpty ? notifications : notifications.filter { Self.matches($0, query: query) })
            .sorted(by: Self.newestFirst)
        self.init(chronological: sorted)
    }

    private init(chronological: [AndroidNotificationSnapshot]) {
        self.chronological = chronological
        inProgress = chronological.filter(\.isInProgress)
        recent = inProgress.isEmpty ? chronological : chronological.filter { !$0.isInProgress }
        badgeTimes = recent.compactMap { Self.isRetainedStatus($0) ? nil : $0.postedAtEpochMilliseconds }
        struct GroupKey: Hashable {
            let packageName: String
            let profileID: String?
        }
        groups = Dictionary(
            grouping: recent, by: { GroupKey(packageName: $0.packageName, profileID: $0.sourceProfileID) }
        )
        .map { key, items in
            NotificationAppGroup(
                packageName: key.packageName, appName: items[0].appName, profileID: key.profileID, items: items)
        }.sorted { lhs, rhs in
            if lhs.items[0].postedAtEpochMilliseconds != rhs.items[0].postedAtEpochMilliseconds {
                return lhs.items[0].postedAtEpochMilliseconds > rhs.items[0].postedAtEpochMilliseconds
            }
            return lhs.id < rhs.id
        }
    }

    private init(_ source: Self, keeping order: NotificationListOrder) {
        func places(_ ids: [String]) -> [String: Int] {
            Dictionary(zip(ids, ids.indices), uniquingKeysWith: { first, _ in first })
        }
        func keep<Value>(_ values: [Value], _ place: (Value) -> Int?) -> [Value] {
            values.enumerated().map { (place($0.element) ?? .max, $0.offset, $0.element) }
                .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
        }
        let rows = places(order.rows)
        let groups = places(order.groups)
        func kept(_ items: [AndroidNotificationSnapshot]) -> [AndroidNotificationSnapshot] {
            keep(items) { rows[$0.id] }
        }
        chronological = kept(source.chronological)
        inProgress = kept(source.inProgress)
        recent = kept(source.recent)
        badgeTimes = source.badgeTimes
        self.groups = keep(source.groups) { groups[$0.id] }.map { group in
            NotificationAppGroup(
                packageName: group.packageName, appName: group.appName, profileID: group.profileID,
                items: kept(group.items),
                stacked: groups[group.id] == nil ? nil : order.stacked.contains(group.id))
        }
    }

    func held(_ order: NotificationListOrder?) -> Self { order.map { Self(self, keeping: $0) } ?? self }

    func filtered(search: String) -> Self {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return self }
        return Self(chronological: chronological.filter { Self.matches($0, query: query) })
    }

    func unseenCount(lastViewed: Date?) -> Int {
        let cutoff = (lastViewed ?? .distantPast).timeIntervalSince1970 * 1_000
        var lower = 0
        var upper = badgeTimes.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if Double(badgeTimes[middle]) > cutoff { lower = middle + 1 } else { upper = middle }
        }
        return lower
    }

    private static func matches(_ item: AndroidNotificationSnapshot, query: String) -> Bool {
        item.appName.localizedStandardContains(query) || item.packageName.localizedStandardContains(query)
            || item.title.localizedStandardContains(query) || item.body.localizedStandardContains(query)
            || item.ownReply?.localizedStandardContains(query) == true
    }

    static func isRetainedStatus(_ item: AndroidNotificationSnapshot) -> Bool {
        item.isInProgress || !item.isBulkDismissible
    }

    static func newestFirst(_ lhs: AndroidNotificationSnapshot, _ rhs: AndroidNotificationSnapshot) -> Bool {
        if lhs.postedAtEpochMilliseconds != rhs.postedAtEpochMilliseconds {
            return lhs.postedAtEpochMilliseconds > rhs.postedAtEpochMilliseconds
        }
        return lhs.id < rhs.id
    }
}

enum NotificationDateLabel {
    enum Day: Equatable { case today, yesterday, older }

    static func day(for date: Date, now: Date, calendar: Calendar) -> Day {
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return .yesterday
        }
        return .older
    }

    static func text(
        for milliseconds: Int64, now: Date = Date(), calendar: Calendar = .current,
        language: AppLanguage = L10n.language
    ) -> String {
        NotificationDateFormatCache.shared.text(for: milliseconds, now: now, calendar: calendar, language: language)
    }
}

final class NotificationSnapshotCache {
    private var revision: UInt64?
    private var base = NotificationListSnapshot([])
    private var searchKey = ""
    private var searchLocale = ""
    private var searchResult: NotificationListSnapshot?
    private(set) var buildCount = 0
    private(set) var filterCount = 0

    func value(revision: UInt64, notifications: [AndroidNotificationSnapshot], search: String = "")
        -> NotificationListSnapshot
    {
        if self.revision != revision {
            base = NotificationListSnapshot(notifications)
            self.revision = revision
            searchResult = nil
            buildCount += 1
        }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return base }
        let locale = Locale.current.identifier
        if query != searchKey || locale != searchLocale || searchResult == nil {
            searchResult = base.filtered(search: query)
            searchKey = query
            searchLocale = locale
            filterCount += 1
        }
        return searchResult ?? base
    }
}
