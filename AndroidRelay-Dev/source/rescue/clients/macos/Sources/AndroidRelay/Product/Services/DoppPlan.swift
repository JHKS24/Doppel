import AndroidRelayCore
import EventKit
import Foundation

struct DoppPlan: Identifiable, Sendable {
    var id = UUID()
    var sourceID: UUID?
    var isEvent: Bool
    var title: String
    var start: Date
    var end: Date
    var place = ""
    var notify = true
    var dateConfirmed: Bool
    var evidence: String

    init(text: String, title: String, isEvent: Bool, sourceID: UUID? = nil, now: Date = Date()) {
        self.sourceID = sourceID
        self.isEvent = isEvent
        self.title = title
        evidence = text
        let when = DoppWhen.resolve(text, base: now, allowRelative: sourceID == nil)
        let detector = when == nil ? try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) : nil
        let match = detector?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        let found = when?.date ?? match?.date
        let proposed = found ?? now.addingTimeInterval(3600)
        start = proposed
        let duration = match?.duration ?? 0
        end = proposed.addingTimeInterval(duration > 0 ? duration : 3600)
        let explicitDay =
            text.range(
                of:
                    #"(?i)오늘|내일|모레|[월화수목금토일]요일|\d{1,2}\s*월\s*\d{1,2}\s*일|\d{1,4}[-./]\d{1,2}[-./]\d{1,2}|\b(today|tomorrow|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#,
                options: .regularExpression) != nil
        let explicitTime =
            text.range(
                of:
                    #"(?i)\d{1,2}:\d{2}|(?:\d{1,2}|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열)\s*시(?:간)?(?=$|\s|에|로|부터|까지)|\d{1,2}\s*[ap]m\b"#,
                options: .regularExpression) != nil
        dateConfirmed = found != nil && proposed > now && explicitDay && explicitTime && sourceID == nil
    }

    var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && dateConfirmed && (!isEvent || start < end)
    }

    enum Failure: Error { case denied, noDestination, incomplete }

    @MainActor func add() async throws {
        guard valid else { throw Failure.incomplete }
        let store = EKEventStore()
        if isEvent {
            guard try await store.requestWriteOnlyAccessToEvents() else { throw Failure.denied }
            guard let target = store.defaultCalendarForNewEvents else { throw Failure.noDestination }
            let event = EKEvent(eventStore: store)
            event.calendar = target
            event.title = title
            event.startDate = start
            event.endDate = end
            if !place.isEmpty { event.location = place }
            if notify { event.addAlarm(EKAlarm(relativeOffset: 0)) }
            try store.save(event, span: .thisEvent)
        } else {
            guard try await store.requestFullAccessToReminders() else { throw Failure.denied }
            guard let list = store.defaultCalendarForNewReminders() else { throw Failure.noDestination }
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = list
            reminder.title = title
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute], from: start)
            if notify { reminder.addAlarm(EKAlarm(absoluteDate: start)) }
            try store.save(reminder, commit: true)
        }
    }
}
