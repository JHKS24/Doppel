import AndroidRelayCore
import Foundation

extension RelayFormat {
    static func notificationDate(
        _ milliseconds: Int64, now: Date = Date(), calendar: Calendar = .current,
        language: AppLanguage = L10n.language
    ) -> String {
        let formatter: NotificationDateFormatCache = cached("relay.notifications.dates") { _ in .shared }
        return formatter.text(for: milliseconds, now: now, calendar: calendar, language: language)
    }
}

final class NotificationDateFormatCache: @unchecked Sendable {
    static let shared = NotificationDateFormatCache()
    static let labelLimit = 512
    private let lock = NSLock()
    private var language: AppLanguage?
    private var calendar: Calendar?
    private var day: Date?
    private var formatters: [String: DateFormatter] = [:]
    private var labels: [Int64: String] = [:]

    func text(for milliseconds: Int64, now: Date, calendar: Calendar, language: AppLanguage) -> String {
        lock.lock()
        defer { lock.unlock() }
        if self.language != language || self.calendar != calendar {
            self.language = language
            self.calendar = calendar
            formatters.removeAll()
            labels.removeAll()
        }
        let day = calendar.startOfDay(for: now)
        if self.day != day {
            self.day = day
            labels.removeAll()
        }
        if let label = labels[milliseconds] { return label }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        let classification = NotificationDateLabel.day(for: date, now: now, calendar: calendar)
        let format: String
        if classification == .older {
            format = calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "MMMMd" : "yMMMMd"
        } else {
            format = "time"
        }
        let formatter: DateFormatter
        if let cached = formatters[format] {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.locale = language.locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            if format == "time" {
                formatter.timeStyle = .short
            } else {
                formatter.setLocalizedDateFormatFromTemplate(format)
            }
            formatters[format] = formatter
        }
        let formatted = formatter.string(from: date)
        let label = classification == .yesterday ? L10n.render("어제 \(formatted)", language: language) : formatted
        if labels.count >= Self.labelLimit { labels.removeAll(keepingCapacity: true) }
        labels[milliseconds] = label
        return label
    }
}
