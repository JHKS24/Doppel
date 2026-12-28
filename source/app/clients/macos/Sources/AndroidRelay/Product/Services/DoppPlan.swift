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
    var lead: TimeInterval = 0
    var dateConfirmed: Bool
    var evidence: String

    init(text: String, title: String, isEvent: Bool, sourceID: UUID? = nil, received: Date? = nil, now: Date = Date()) {
        self.sourceID = sourceID
        self.isEvent = isEvent
        self.title = title
        evidence = text
        let when = DoppWhen.resolve(text, base: received ?? now, allowRelative: sourceID == nil)
        let detector: NSDataDetector?
        do {
            detector = when == nil ? try NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) : nil
        } catch {
            ProductDiagnostics.shared.recordDopp(.dateDetector, error: error)
            detector = nil
        }
        let match = detector?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        let found = when?.date ?? match?.date
        let proposed = found ?? now.addingTimeInterval(3600)
        start = proposed
        if let when, let alarm = when.alarm { lead = max(0, when.date.timeIntervalSince(alarm)) }
        let duration = match?.duration ?? 0
        end =
            when.flatMap { DoppWhen.rangeEnd(text, start: $0.date, base: received ?? now) }
            ?? proposed.addingTimeInterval(duration > 0 ? duration : 3600)
        dateConfirmed =
            proposed > now && when?.hasTime == true && when?.guessed == false
            && (DoppWhen.writtenDay(text, base: received ?? now) != nil
                || (sourceID == nil
                    && text.range(of: DoppWhen.relativePattern, options: [.regularExpression, .caseInsensitive]) != nil))
    }

    var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && dateConfirmed && (!isEvent || start < end)
    }

    func alarmDate(now: Date = Date()) -> Date {
        let alarm = start.addingTimeInterval(-lead)
        return start > now && alarm < now ? start : alarm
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
            if notify { event.addAlarm(EKAlarm(relativeOffset: alarmDate().timeIntervalSince(start))) }
            try store.save(event, span: .thisEvent)
        } else {
            guard try await store.requestFullAccessToReminders() else { throw Failure.denied }
            guard let list = store.defaultCalendarForNewReminders() else { throw Failure.noDestination }
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = list
            reminder.title = title
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute], from: start)
            if notify { reminder.addAlarm(EKAlarm(absoluteDate: alarmDate())) }
            try store.save(reminder, commit: true)
        }
    }
}
