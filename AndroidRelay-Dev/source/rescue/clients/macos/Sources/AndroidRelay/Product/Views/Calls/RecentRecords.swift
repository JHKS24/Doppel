import AndroidRelayCore
import Foundation

enum CallHistoryReach {
    static let limit = 100
    static func note(calls: Int, narrowed: Bool) -> String? {
        guard calls >= limit else { return nil }
        return narrowed ? L10n.render("최근 통화 \(limit)건에서만 찾았어요") : L10n.render("최근 통화 \(limit)건까지 보여요")
    }
}

struct RecentGroup: Identifiable {
    enum Kind: Hashable, RawRepresentable {
        case call(CallHistoryPayload.Direction), received, sent
        init?(rawValue: String) {
            switch rawValue {
            case "received": self = .received
            case "sent": self = .sent
            default:
                guard let direction = CallHistoryPayload.Direction(rawValue: rawValue) else { return nil }
                self = .call(direction)
            }
        }
        var rawValue: String {
            switch self {
            case .received: "received"
            case .sent: "sent"
            case .call(let direction): direction.rawValue
            }
        }
        var title: String {
            switch self {
            case .call(let direction): CallPresentation.direction(direction)
            case .received: L10n.render("문자 수신")
            case .sent: L10n.render("문자 발신")
            }
        }
        var messageDirection: String? {
            switch self {
            case .received: "arrow.down.left"
            case .sent: "arrow.up.right"
            case .call: nil
            }
        }
        var symbol: String {
            switch self {
            case .call(.incoming): "arrow.down.left"
            case .call(.outgoing): "arrow.up.right"
            case .call(let direction): CallPresentation.symbol(direction)
            case .received: "message.fill"
            case .sent: "message"
            }
        }
    }
    struct Event: Identifiable {
        let id: String
        let time: Int64
        let seconds: Int?
        var date: Date { Date(timeIntervalSince1970: Double(time) / 1_000) }
    }
    let kind: Kind
    let country: String?
    let number: String
    let key: String
    let name: String
    let thread: String?
    var events: [Event]
    var latest: Event { events[0] }
    private(set) var id: String
    var missedIDs: [String] { kind == .call(.missed) ? events.map(\.id) : [] }
    func holds(_ record: String) -> Bool { events.contains { Self.record(kind, thread, $0) == record } }
    private static func record(_ kind: Kind, _ thread: String?, _ event: Event) -> String {
        guard let thread else { return "call/" + event.id }
        return "text/\(thread)/\(kind == .sent ? "out" : "in")/\(event.time)"
    }
    var displayNumber: String { Self.displayNumber(number, country: country) }
    static func displayNumber(_ number: String, country: String?) -> String {
        let korean =
            country?.uppercased() == "KR"
            || (country == nil && L10n.language.locale.language.languageCode?.identifier == "ko")
        let digits = PhoneRecipient.normalized(number)
        let local = digits.hasPrefix("+82") ? "0" + digits.dropFirst(3) : digits
        guard korean, number == digits, local.allSatisfy(\.isNumber) else { return number }
        if local.count == 8, local.hasPrefix("1") { return "\(local.prefix(4))-\(local.suffix(4))" }
        let area = local.hasPrefix("02") ? 2 : local.hasPrefix("050") ? 4 : 3
        guard local.hasPrefix("0"), (7...8).contains(local.count - area) else { return number }
        return "\(local.prefix(area))-\(local.dropFirst(area).dropLast(4))-\(local.suffix(4))"
    }
    var title: String {
        let label = name == number ? displayNumber : Self.displayNumber(name, country: country)
        return events.count > 1 ? "\(label) (\(events.count))" : label
    }

    private init(kind: Kind, country: String?, number: String, key: String, name: String, thread: String?, event: Event)
    {
        self.kind = kind
        self.country = country
        self.number = number
        self.key = key
        self.name = name
        self.thread = thread
        events = [event]
        id = Self.record(kind, thread, event)
    }

    static func make(
        calls: [CallHistoryPayload], threads: [AndroidMessageThread],
        histories: [String: [AndroidTextMessage]], country: String?, calendar: Calendar = .current,
        contact: (String) -> String?
    ) -> [Self] {
        var rows: [Self] = []
        for call in calls {
            let name = call.displayName.flatMap { MessageSender.knownName($0) } ?? contact(call.number)
            let key = PhoneRecipient.comparisonKey(call.number, identity: call.phoneNumberIdentity, countryISO: country)
            rows.append(
                Self(
                    kind: .call(call.direction), country: country, number: call.number,
                    key: PhoneRecipient.validated(call.number, forMessage: false) != nil ? key : "",
                    name: name ?? (call.number.isEmpty ? L10n.render("알 수 없는 발신자") : call.number), thread: nil,
                    event: Event(id: call.id, time: call.startedAtEpochMilliseconds, seconds: call.durationSeconds)))
        }
        for thread in threads {
            let number =
                thread.address.hasPrefix("#CMAS#") || thread.participantsResolved == false
                    || thread.fieldsV2?.group == true
                    || (thread.fieldsV2?.participants.filter { !$0.isSelf }.count ?? 1) != 1
                ? "" : thread.address
            let history = (histories[thread.id] ?? []).filter {
                let latest =
                    $0.isOutgoing ? thread.newestOutgoingAtEpochMilliseconds : thread.newestIncomingAtEpochMilliseconds
                return $0.sentAtEpochMilliseconds
                    <= min(latest ?? thread.updatedAtEpochMilliseconds, thread.updatedAtEpochMilliseconds)
            }
            let display = thread.titleForDisplay(history: history)
            let name = display == number && !number.isEmpty ? (contact(number) ?? display) : display
            var newest: [Kind: Int64] = [:]
            func add(_ kind: Kind, _ time: Int64, _ id: String) {
                rows.append(
                    Self(
                        kind: kind, country: country, number: number, key: thread.id,
                        name: name, thread: thread.id,
                        event: Event(id: thread.id + "/" + id, time: time, seconds: nil)))
                newest[kind] = max(time, newest[kind] ?? 0)
            }
            for message in history {
                switch MessageProviderState.resolve(message: message) {
                case .received: add(.received, message.sentAtEpochMilliseconds, message.id)
                case .sent, .delivered: add(.sent, message.sentAtEpochMilliseconds, message.id)
                default: continue
                }
            }
            if let time = thread.newestIncomingAtEpochMilliseconds, time > (newest[.received] ?? 0) {
                add(.received, time, "incoming/\(time)")
            }
            if let time = thread.newestOutgoingAtEpochMilliseconds, time > (newest[.sent] ?? 0) {
                add(.sent, time, "outgoing/\(time)")
            }
        }
        rows.sort { $0.latest.time == $1.latest.time ? $0.id < $1.id : $0.latest.time > $1.latest.time }
        var result: [Self] = []
        for row in rows {
            if !row.key.isEmpty, let last = result.indices.last, result[last].kind == row.kind,
                result[last].key == row.key,
                calendar.isDate(result[last].latest.date, inSameDayAs: row.latest.date)
            {
                result[last].events.append(row.latest)
                result[last].id = row.id
            } else {
                result.append(row)
            }
        }
        return result
    }

    func matches(_ query: String) -> Bool {
        let digits = PhoneRecipient.searchNumber(query)
        return query.isEmpty || name.localizedCaseInsensitiveContains(query)
            || number.localizedCaseInsensitiveContains(query)
            || PhoneRecipient.matchesNumber(PhoneRecipient.normalized(number), query: digits)
    }
}

extension ProductPhoneModel {
    func recentCallID(for number: String, includeMessages: Bool) -> String? {
        let key = recipientKey(number)
        return recentRecords(includeMessages: includeMessages).first {
            $0.thread == nil && !$0.key.isEmpty && $0.key == key
        }?.id
    }

    func recentRecords(includeMessages: Bool, calendar: Calendar = .current) -> [RecentGroup] {
        if let recentGroups, recentGroups.withMessages == includeMessages,
            recentGroups.country == phoneNumberCountryISO,
            recentGroups.language == L10n.language, recentGroups.calendar == calendar
        {
            return recentGroups.groups
        }
        var history = includeMessages ? completedOfflineHistories() : [:]
        if includeMessages, let selected, !messages.isEmpty {
            history[selected] = messages.filter { $0.threadID == selected }
        }
        let groups = RecentGroup.make(
            calls: calls, threads: includeMessages ? threads : [], histories: history,
            country: phoneNumberCountryISO, calendar: calendar, contact: contactName(for:))
        recentGroups = (includeMessages, phoneNumberCountryISO, L10n.language, calendar, groups)
        return groups
    }
}
