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

    func titleForDisplay(history: [AndroidTextMessage]) -> String {
        guard MessageSender.knownName(displayName) == nil, address.isEmpty, fieldsV2?.group != true else {
            return conversationTitle
        }
        let sender = history.first { $0.threadID == id && !$0.address.isEmpty }
        return MessageSender.label(name: nil, address: sender?.address ?? "")
    }
}

extension ProductPhoneModel {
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
    private var result: [MessageThreadEntry] = []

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
    func filtered(
        query: String, unreadOnly: Bool, device: String?, seen: PhoneSeenState,
        includeViewed: Bool = true
    ) -> [MessageThreadEntry] {
        let locale = Locale.current.identifier
        if cachedQuery == query, cachedUnreadOnly == unreadOnly, cachedIncludeViewed == includeViewed,
            cachedDevice == device, cachedLocale == locale
        {
            return result
        }
        let numberQuery = PhoneRecipient.normalized(query)
        let addressQuery = numberQuery.isEmpty ? query : numberQuery
        result = entries.filter { entry in
            if unreadOnly {
                guard let device, entry.thread.unreadCount > 0 else { return false }
                if !includeViewed && seen.macEvidence(entry.thread, device: device) == .seen { return false }
            }
            return query.isEmpty || entry.thread.conversationTitle.localizedCaseInsensitiveContains(query)
                || entry.normalizedAddress.contains(addressQuery)
                || entry.thread.lastMessage.localizedCaseInsensitiveContains(query)
        }
        cachedQuery = query
        cachedUnreadOnly = unreadOnly
        cachedIncludeViewed = includeViewed
        cachedDevice = device
        cachedLocale = locale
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
    func invalidate() {
        valid = false
        rows = []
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
        enum Source { case provider(AndroidTextMessage), local(LocalOutgoingMessage) }
        var merged: [(timestamp: Int64, rank: Int, order: Int, source: Source)] = []
        merged.reserveCapacity(messages.count + local.count)
        for (order, message) in messages.enumerated() {
            merged.append((message.sentAtEpochMilliseconds, 0, order, .provider(message)))
        }
        for (order, item) in local.enumerated() where item.providerID.map({ !shown.contains($0) }) ?? true {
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
                next.append(
                    MessageHistoryRow(
                        id: "provider:" + message.id, message: message, local: byProvider[message.id],
                        timestamp: message.sentAtEpochMilliseconds, startsDay: startsDay,
                        codes: VerificationCodeDetector.codes(in: message.body),
                        attachments: (message.attachments ?? []).uniqueIdentities()))
            case .local(let item):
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
    static func match(_ contacts: [ProductContact], query: String) -> [ProductContact] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let number = PhoneRecipient.normalized(query)
        return Array(
            contacts.lazy.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || (!number.isEmpty && PhoneRecipient.normalized($0.number).contains(number))
            }.prefix(MessagePolicy.recipientSuggestionLimit))
    }
}
