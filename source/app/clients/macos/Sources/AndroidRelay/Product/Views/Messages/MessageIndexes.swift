import AndroidRelayCore
import Foundation

enum MessageSender {
    static func knownName(_ value: String) -> String? {
        switch value {
        case "", "참여자 확인 불가", "Participants unavailable", "알 수 없는 발신자", "Unknown Sender", "Unknown sender": nil
        default: value
        }
    }

    static func label(name: String?, address: String) -> String {
        if address == "#CMAS#Amber" || name == "#CMAS#Amber" { return L10n.render("실종경보문자") }
        return name.flatMap(knownName) ?? knownName(address) ?? L10n.render("알 수 없는 발신자")
    }
}

extension AndroidMessageThread {
    var conversationTitle: String { MessageSender.label(name: displayName, address: address) }

    var shownMessage: String {
        switch (lastMessageKind, lastMessage) {
        case ("photo", _), (nil, "사진"), (nil, "Photos"), (nil, "Photo"): L10n.render("사진|item")
        case ("video", _), (nil, "동영상"), (nil, "Videos"), (nil, "Video"): L10n.render("동영상|item")
        case ("audio", _), (nil, "오디오"), (nil, "Audio"): L10n.render("오디오")
        case ("file", _), (nil, "파일"), (nil, "Files"), (nil, "File"): L10n.render("파일|item")
        case ("message", _), (nil, "메시지"), (nil, "Messages"), (nil, "Message"): L10n.render("메시지|item")
        case ("attachments", _), (nil, _):
            lastMessage.wholeMatch(of: /첨부 ([0-9]+)개|([0-9]+) attachments?/).map {
                L10n.render("첨부 \($0.1 ?? $0.2 ?? "")개")
            } ?? lastMessage
        default: lastMessage
        }
    }

    func titleForDisplay(history: [AndroidTextMessage]) -> String {
        guard MessageSender.knownName(displayName) == nil, address.isEmpty, fieldsV2?.group != true else {
            return conversationTitle
        }
        let sender = history.first { $0.threadID == id && !$0.address.isEmpty }
        return MessageSender.label(name: nil, address: sender?.address ?? "")
    }
}

extension ProductPhoneModel {
    func groupSender(_ message: AndroidTextMessage?) -> String? {
        guard let message, !message.isOutgoing,
            message.fieldsV2?.group == true || messageThreadIndex[message.threadID]?.fieldsV2?.group == true
        else { return nil }
        let name = PhoneRecipient.validated(message.address) == nil ? nil : contactName(for: message.address)
        return MessageSender.label(name: name, address: message.address)
    }

    func conversationTitle(_ thread: AndroidMessageThread) -> String {
        if selected == thread.id && !messages.isEmpty { return thread.titleForDisplay(history: messages) }
        guard let cached = messageHistoryCache[thread.id], cached.device == (seenDevice ?? retainedReadDevice),
            cached.context == contextGeneration
        else { return thread.conversationTitle }
        return thread.titleForDisplay(history: cached.rows)
    }
}

struct MessageThreadEntry: Identifiable {
    let thread: AndroidMessageThread
    let normalizedAddress: String
    let code: String?
    var id: String { thread.id }
}

final class MessageThreadIndex {
    private var entries: [MessageThreadEntry] = []
    private var offsets: [String: Int] = [:]
    subscript(_ id: String) -> AndroidMessageThread? {
        offsets[id].map { entries[$0].thread }
    }
    private var cachedQuery: String?
    private var cachedUnreadOnly = false
    private var cachedIncludeViewed = true
    private var cachedDevice: String?
    private var cachedLocale: String?
    private var cachedLanguage: AppLanguage?
    private var result: [MessageThreadEntry] = []
    private var chosen: String?
    private var chosenStays = false

    func update(_ threads: [AndroidMessageThread]) {
        var next: [String: Int] = [:]
        next.reserveCapacity(threads.count)
        let previous = entries
        entries = threads.enumerated().map { offset, thread in
            if next[thread.id] == nil { next[thread.id] = offset }
            if let index = offsets[thread.id], previous[index].thread == thread { return previous[index] }
            return MessageThreadEntry(
                thread: thread, normalizedAddress: PhoneRecipient.normalized(thread.address),
                code: VerificationCodeDetector.codes(in: thread.lastMessage).first)
        }
        offsets = next
        result = []
        invalidateUnread()
    }
    func invalidateUnread() { cachedQuery = nil }
    func choose(_ id: String?, device: String?, seen: PhoneSeenState) {
        chosen = id
        chosenStays =
            cachedUnreadOnly
            && id.flatMap { offsets[$0] }.map {
                isUnread(entries[$0].thread, device: device, seen: seen, includeViewed: cachedIncludeViewed)
            } == true
        if cachedUnreadOnly { cachedQuery = nil }
    }
    private func isUnread(_ thread: AndroidMessageThread, device: String?, seen: PhoneSeenState, includeViewed: Bool)
        -> Bool
    {
        guard let device, thread.unreadCount > 0 else { return false }
        return includeViewed || seen.macEvidence(thread, device: device) != .seen
    }
    func filtered(
        query: String, unreadOnly: Bool, device: String?, seen: PhoneSeenState,
        includeViewed: Bool = true, title: (AndroidMessageThread) -> String = { $0.conversationTitle }
    ) -> [MessageThreadEntry] {
        let locale = Locale.current.identifier
        if cachedQuery == query, cachedUnreadOnly == unreadOnly, cachedIncludeViewed == includeViewed,
            cachedDevice == device, cachedLocale == locale, cachedLanguage == L10n.language
        {
            return result
        }
        let numberQuery = PhoneRecipient.searchNumber(query)
        if !unreadOnly { chosenStays = false }
        result = entries.filter { entry in
            if unreadOnly {
                let unread = isUnread(entry.thread, device: device, seen: seen, includeViewed: includeViewed)
                if entry.id == chosen, unread { chosenStays = true }
                guard unread || chosenStays && entry.id == chosen else { return false }
            }
            if query.isEmpty || title(entry.thread).localizedCaseInsensitiveContains(query)
                || PhoneRecipient.matchesNumber(entry.normalizedAddress, query: numberQuery)
                || entry.thread.lastMessage.localizedCaseInsensitiveContains(query)
            {
                return true
            }
            let preview = MessageProviderState.preview(entry.thread)
            return preview != entry.thread.lastMessage && preview.localizedCaseInsensitiveContains(query)
        }
        cachedQuery = query
        cachedUnreadOnly = unreadOnly
        cachedIncludeViewed = includeViewed
        cachedDevice = device
        cachedLocale = locale
        cachedLanguage = L10n.language
        return result
    }
}

struct MessageHistoryRow: Identifiable {
    let id: String
    let message: AndroidTextMessage?
    let local: LocalOutgoingMessage?
    let timestamp: Int64
    let startsDay: Bool
    let codes: [String]
    let attachments: [AndroidMessageAttachment]
    var outgoing: Bool { message?.isOutgoing ?? true }
    var body: String { message?.body ?? local?.body ?? "" }
}

final class MessageHistoryIndex {
    private var rows: [MessageHistoryRow] = []
    private var valid = false
    private var threadID: String?
    private var calendar: Calendar?
    private var shownLocally = Set<String>()
    private var sentRows: [String: String] = [:]
    func invalidate() {
        valid = false
        rows = []
    }
    func forgetThread() {
        invalidate()
        threadID = nil
    }
    func snapshot(
        messages: [AndroidTextMessage], outgoing: [LocalOutgoingMessage],
        threadID: String, calendar: Calendar = .current
    ) -> [MessageHistoryRow] {
        if valid, self.threadID == threadID, self.calendar == calendar { return rows }
        let local = outgoing.filter { $0.threadID == threadID }
        let byProvider = Dictionary(
            local.compactMap { item in item.providerID.map { ($0, item) } },
            uniquingKeysWith: { first, _ in first })
        let shown = Set(messages.map(\.id))
        if self.threadID != threadID {
            shownLocally.removeAll()
            sentRows.removeAll()
        } else {
            shownLocally.formIntersection(local.map(\.id))
            sentRows = sentRows.filter { shown.contains($0.key) }
        }
        enum Source { case provider(AndroidTextMessage), local(LocalOutgoingMessage) }
        var merged: [(timestamp: Int64, rank: Int, order: Int, source: Source)] = []
        merged.reserveCapacity(messages.count + local.count)
        for (order, message) in messages.enumerated() {
            merged.append((message.sentAtEpochMilliseconds, 0, order, .provider(message)))
        }
        for (order, item) in local.enumerated() where item.providerID.map({ !shown.contains($0) }) ?? true {
            if item.providerPresent == false, item.state == .sent || item.state == .delivered { continue }
            merged.append((item.timestamp, 1, order, .local(item)))
        }
        merged.sort { ($0.timestamp, $0.rank, $0.order) < ($1.timestamp, $1.rank, $1.order) }
        var previous: Int64?
        var next: [MessageHistoryRow] = []
        next.reserveCapacity(merged.count)
        for entry in merged {
            let startsDay = MessageDateText.startsDay(entry.timestamp, after: previous, calendar: calendar)
            switch entry.source {
            case .provider(let message):
                if let sent = byProvider[message.id], shownLocally.contains(sent.id) {
                    sentRows[message.id] = "local:" + sent.id
                }
                next.append(
                    MessageHistoryRow(
                        id: sentRows[message.id] ?? "provider:" + message.id, message: message,
                        local: byProvider[message.id],
                        timestamp: message.sentAtEpochMilliseconds, startsDay: startsDay,
                        codes: VerificationCodeDetector.codes(in: message.body),
                        attachments: (message.attachments ?? []).uniqueIdentities()))
            case .local(let item):
                shownLocally.insert(item.id)
                next.append(
                    MessageHistoryRow(
                        id: "local:" + item.id, message: nil, local: item, timestamp: item.timestamp,
                        startsDay: startsDay, codes: [], attachments: []))
            }
            previous = entry.timestamp
        }
        self.threadID = threadID
        self.calendar = calendar
        rows = next
        valid = true
        return rows
    }
}

enum MessageReceiptRetention {
    static func retained(_ items: [LocalOutgoingMessage], limit: Int = MessagePolicy.confirmedReceiptLimit)
        -> [LocalOutgoingMessage]
    {
        var remaining = max(0, limit)
        return items.reversed().filter { item in
            guard item.providerID != nil, item.state == .sent || item.state == .delivered else { return true }
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }.reversed()
    }
}

enum ContactAvatarContent: Equatable {
    case initial(String), symbol(String)
    static func resolve(_ name: String) -> Self {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return .symbol("person.fill") }
        guard trimmed.contains(where: { $0.isLetter }) else {
            return .symbol(trimmed.contains(where: { $0.isNumber }) ? "phone.fill" : "person.fill")
        }
        return first.isNumber ? .symbol("person.fill") : .initial(String(first))
    }
}

enum MessageRecipientSuggestions {
    struct Candidate: Identifiable {
        let id: String
        let number: String
        let contact: ProductContact?
        var title: String { contact?.name ?? L10n.render("\(number) 번호 사용") }
    }

    static func singleTypedRecipient(_ candidates: [Candidate], query: String, released: String? = nil) -> Candidate? {
        guard query != released, candidates.count == 1, let candidate = candidates.first,
            let number = PhoneRecipient.validated(query),
            candidate.number == number, (8...15).contains(number.filter(\.isNumber).count)
        else { return nil }
        if let prefix = ["010", "+8210", "008210"].first(where: { number.hasPrefix($0) }),
            number.count != prefix.count + 8
        {
            return nil
        }
        if number.hasPrefix("+1"), number.count != 12 { return nil }
        return candidate
    }

    private static func aliases(_ number: String, country: String?) -> [String] {
        country == "KR" ? PhoneNumberFormatting.koreanLookupAliases(number) : [number]
    }

    static func candidates(_ contacts: [ProductContact], query: String, country: String?) -> [Candidate] {
        let matches = match(contacts, query: query, country: country)
        var result = [Candidate]()
        let typed = PhoneRecipient.validated(query)
        let aliases = typed.map { aliases($0, country: country) } ?? []
        if let typed {
            result.append(
                Candidate(
                    id: "typed:" + typed, number: typed,
                    contact:
                        matches.first { PhoneRecipient.normalized($0.number) == PhoneRecipient.normalized(typed) }
                        ?? matches.first { aliases.contains(PhoneRecipient.normalized($0.number)) }))
        }
        for contact in matches where !aliases.contains(PhoneRecipient.normalized(contact.number)) {
            result.append(Candidate(id: contact.id, number: contact.number, contact: contact))
        }
        return result
    }

    static func match(_ contacts: [ProductContact], query: String, country: String?) -> [ProductContact] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let number = PhoneRecipient.searchNumber(query)
        let aliases = number.isEmpty ? [] : aliases(number, country: country)
        return contacts.filter {
            ($0.name.localizedCaseInsensitiveContains(query)
                || aliases.contains(PhoneRecipient.normalized($0.number))
                || PhoneRecipient.matchesNumber(PhoneRecipient.normalized($0.number), query: number))
                && PhoneRecipient.validated($0.number) != nil
        }
    }
}
