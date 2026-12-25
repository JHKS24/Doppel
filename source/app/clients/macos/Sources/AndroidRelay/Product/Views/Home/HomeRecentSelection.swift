import AndroidRelayCore
import Foundation

enum HomeRecentSelection {
    static let notificationLimit = 3

    static func notifications(_ items: [AndroidNotificationSnapshot]) -> [AndroidNotificationSnapshot] {
        var result: [AndroidNotificationSnapshot] = []
        result.reserveCapacity(notificationLimit + 1)
        for item in items {
            let index =
                result.firstIndex {
                    newer(item.postedAtEpochMilliseconds, item.id, than: $0.postedAtEpochMilliseconds, $0.id)
                } ?? result.endIndex
            guard index < notificationLimit else { continue }
            result.insert(item, at: index)
            if result.count > notificationLimit { result.removeLast() }
        }
        return result
    }
    static let callLimit = 4

    static func calls(_ items: [CallHistoryPayload]) -> [CallHistoryPayload] {
        Array(
            items.sorted {
                newer($0.startedAtEpochMilliseconds, $0.id, than: $1.startedAtEpochMilliseconds, $1.id)
            }.prefix(callLimit))
    }
    static func newest<T>(_ items: [T], date: (T) -> Date, id: (T) -> String) -> T? {
        items.reduce(nil) { current, item in
            guard let current else { return item }
            let itemDate = date(item)
            let currentDate = date(current)
            return (itemDate == currentDate ? id(item) < id(current) : itemDate > currentDate) ? item : current
        }
    }
    private static func newer<T: Comparable>(_ date: T, _ id: String, than otherDate: T, _ otherID: String) -> Bool {
        date == otherDate ? id < otherID : date > otherDate
    }
}
