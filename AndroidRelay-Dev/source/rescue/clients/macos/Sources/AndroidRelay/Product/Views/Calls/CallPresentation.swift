import AndroidRelayCore
import Foundation

enum ContactListCategory: String, CaseIterable { case all, favorites, frequent }

enum CallPresentation {
    static func direction(_ direction: CallHistoryPayload.Direction) -> String {
        switch direction {
        case .incoming: L10n.render("수신")
        case .outgoing: L10n.render("발신")
        case .missed: L10n.render("부재중")
        case .rejected: L10n.render("거절됨")
        case .unknown: L10n.render("알 수 없음")
        }
    }
    static func symbol(_ direction: CallHistoryPayload.Direction) -> String {
        switch direction {
        case .incoming: "phone.arrow.down.left"
        case .outgoing: "phone.arrow.up.right"
        case .missed: "phone.arrow.down.left.fill"
        case .rejected: "phone.down"
        case .unknown: "phone"
        }
    }
    static func summary(_ call: CallHistoryPayload) -> String {
        let label = direction(call.direction)
        guard call.durationSeconds > 0 else { return label }
        return L10n.render("\(label), \(call.durationSeconds / 60)분 \(call.durationSeconds % 60)초")
    }
    static func clockSummary(_ call: CallHistoryPayload) -> String {
        let label = direction(call.direction)
        return call.durationSeconds > 0
            ? label + ", " + RelayFormat.duration(TimeInterval(call.durationSeconds)) : label
    }
    @MainActor static func dateLabel(_ milliseconds: Int64, now: Date = Date(), calendar: Calendar = .current) -> String
    {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        return calendar.isDate(date, inSameDayAs: now) ? RelayFormat.time(date) : RelayFormat.day(date)
    }
    static func contacts(
        _ contacts: [ProductContact], calls: [CallHistoryPayload],
        category: ContactListCategory, query: String
    ) -> [ProductContact] {
        CallDirectoryIndex(contacts: contacts, calls: calls).contacts(category: category, query: query)
    }
}
