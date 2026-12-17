import AndroidRelayCore
import Foundation

struct RecentGroup: Identifiable {
    enum Kind: Hashable {
        case call(CallHistoryPayload.Direction), received, sent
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
    let id: String
    var displayNumber: String { Self.displayNumber(number, country: country) }
    static func displayNumber(_ number: String, country: String?) -> String {
        let korean =
            country?.uppercased() == "KR"
            || (country == nil && L10n.language.locale.language.languageCode?.identifier == "ko")
        let digits = PhoneRecipient.normalized(number)
        guard korean, number == digits, digits.allSatisfy(\.isNumber) else { return number }
        if digits.count == 8, digits.hasPrefix("1") { return "\(digits.prefix(4))-\(digits.suffix(4))" }
        let area = digits.hasPrefix("02") ? 2 : 3
        guard digits.hasPrefix("0"), (7...8).contains(digits.count - area) else { return number }
        return "\(digits.prefix(area))-\(digits.dropFirst(area).dropLast(4))-\(digits.suffix(4))"
    }
    var title: String {
        let label = name == number ? displayNumber : Self.displayNumber(name, country: country)
        return events.count > 1 ? "\(label) (\(events.count))" : label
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
                    events: [Event(id: call.id, time: call.startedAtEpochMilliseconds, seconds: call.durationSeconds)],
                    id: "call/" + call.id))
        }
        for thread in threads {
            let number =
                thread.address.hasPrefix("#CMAS#") || thread.participantsResolved == false
                    || thread.fieldsV2?.group == true
                    || (thread.fieldsV2?.participants.filter { !$0.isSelf }.count ?? 1) != 1
                ? "" : thread.address
            let history = histories[thread.id] ?? []
            let display = thread.titleForDisplay(history: history)
            let name = display == number && !number.isEmpty ? (contact(number) ?? display) : display
            var newest: [Kind: Int64] = [:]
            func add(_ kind: Kind, _ time: Int64, _ id: String) {
                rows.append(
                    Self(
                        kind: kind, country: country, number: number, key: thread.id,
                        name: name, thread: thread.id,
                        events: [Event(id: thread.id + "/" + id, time: time, seconds: nil)],
                        id: "text/" + thread.id + "/" + id))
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
                result[result.count - 1].events.append(row.latest)
            } else {
                result.append(row)
            }
        }
        return result
    }

    func matches(_ query: String) -> Bool {
        let digits = PhoneRecipient.normalized(query)
        return query.isEmpty || name.localizedCaseInsensitiveContains(query)
            || number.localizedCaseInsensitiveContains(query)
            || (!digits.isEmpty && PhoneRecipient.normalized(number).contains(digits))
    }
}

extension ProductPhoneModel {
    func recentRecords(includeMessages: Bool) -> [RecentGroup] {
        if let recentGroups, recentGroups.withMessages == includeMessages, recentGroups.country == phoneNumberCountryISO
        {
            return recentGroups.groups
        }
        var history = includeMessages ? completedOfflineHistories() : [:]
        if includeMessages, let selected, !messages.isEmpty {
            history[selected] = messages.filter { $0.threadID == selected }
        }
        let groups = RecentGroup.make(
            calls: calls, threads: includeMessages ? threads : [], histories: history,
            country: phoneNumberCountryISO, contact: contactName(for:))
        recentGroups = (includeMessages, phoneNumberCountryISO, groups)
        return groups
    }
}
