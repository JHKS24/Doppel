import AndroidRelayCore
import AppKit
import Combine
import Foundation

struct ConversationDraft<Attachment> {
    var recipient: String?
    var text = ""
    var attachment: Attachment?
    var subscriptionID: String?
}

struct ConversationDraftStore<Attachment> {
    private var entries: [String: ConversationDraft<Attachment>] = [:]
    subscript(_ key: String) -> ConversationDraft<Attachment> {
        get { entries[key] ?? ConversationDraft() }
        set { entries[key] = newValue }
    }
    mutating func move(from source: String, to destination: String) {
        guard source != destination, let value = entries.removeValue(forKey: source) else { return }
        entries[destination] = value
    }
}

@MainActor final class MessageDraftTyping: ObservableObject {}

struct PhoneSeenState: Codable, Equatable {
    struct Thread: Codable, Equatable {
        var timestamp: Int64
        var unread: Int
    }
    var threads: [String: [String: Thread]] = [:]
    var callsViewedAt: [String: Int64] = [:]
    var viewedMissed: [String: Set<String>]?

    enum MacEvidence: Equatable {
        case unseen
        case seen
        case uncertain
    }
    func macEvidence(_ thread: AndroidMessageThread, device: String) -> MacEvidence {
        guard let marker = threads[device]?[thread.id] else { return .unseen }
        if let incoming = thread.newestIncomingAtEpochMilliseconds {
            let more = thread.unreadCount > marker.unread && incoming / 1_000 == marker.timestamp / 1_000
            return incoming > marker.timestamp || more ? .unseen : .seen
        }
        return thread.updatedAtEpochMilliseconds > marker.timestamp ? .uncertain : .seen
    }
    @discardableResult mutating func markSeen(
        _ thread: AndroidMessageThread, device: String, through time: Int64? = nil
    ) -> Bool {
        let marker = Thread(timestamp: time ?? thread.updatedAtEpochMilliseconds, unread: thread.unreadCount)
        if let seen = threads[device]?[thread.id],
            seen.timestamp > marker.timestamp || (seen.timestamp == marker.timestamp && seen.unread >= marker.unread)
        {
            return false
        }
        threads[device, default: [:]][thread.id] = marker
        return true
    }
    mutating func reconcile(_ snapshots: [AndroidMessageThread], device: String, complete: Bool = false) {
        if complete, let previous = threads[device] {
            let present = Set(snapshots.map(\.id))
            threads[device] = previous.filter { present.contains($0.key) }
        }
        for thread in snapshots {
            if var seen = threads[device]?[thread.id], thread.updatedAtEpochMilliseconds >= seen.timestamp,
                thread.unreadCount < seen.unread
            {
                seen.unread = thread.unreadCount
                threads[device]?[thread.id] = seen
            }
        }
    }
    func unseenMissed(id: String, time: Int64, device: String) -> Bool {
        time > (callsViewedAt[device] ?? 0) && viewedMissed?[device]?.contains(id) != true
    }
    func missedCount(_ calls: [CallHistoryPayload], device: String) -> Int {
        calls.filter {
            $0.direction == .missed && unseenMissed(id: $0.id, time: $0.startedAtEpochMilliseconds, device: device)
        }.count
    }
    mutating func confirmMissed(ids: [String], calls: [CallHistoryPayload], device: String) {
        if viewedMissed == nil { viewedMissed = [:] }
        let present = Set(calls.lazy.filter { $0.direction == .missed }.map(\.id))
        let read = (viewedMissed?[device] ?? []).union(ids)
        viewedMissed?[device] = read.intersection(present)
    }
    mutating func markCallsViewed(device: String, at: Int64, calls: [CallHistoryPayload]) {
        viewedMissed?[device] = nil
        callsViewedAt[device] = max(
            callsViewedAt[device] ?? 0, at,
            calls.map(\.startedAtEpochMilliseconds).max() ?? 0)
    }
}

enum MessageReturnAction: Equatable {
    case send, newline, inputMethod
    static func resolve(modifiers: NSEvent.ModifierFlags, hasMarkedText: Bool) -> Self {
        if hasMarkedText || !modifiers.isDisjoint(with: [.control, .command, .function]) { return .inputMethod }
        return modifiers.isDisjoint(with: [.shift, .option]) ? .send : .newline
    }
}

enum PhoneRecipient {
    static func comparisonKey(_ value: String, identity: V2PhoneNumberIdentity? = nil, countryISO: String? = nil)
        -> String
    {
        let number = normalized(value)
        guard let countryISO, let identity, identity.countryISO == countryISO,
            normalized(identity.number) == number, validated(value) != nil
        else { return number }
        return identity.e164 ?? number
    }
    static func normalized(_ value: String) -> String {
        value.filter { $0.isASCII && ($0.isNumber || $0 == "+" || $0 == "*" || $0 == "#") }
    }
    static func validated(_ value: String, forMessage: Bool = true) -> String? {
        let allowed = CharacterSet(charactersIn: forMessage ? "+#0123456789" : "+0123456789*#")
        let trimmed = PhoneNumberFormatting.withoutDisplayFormatting(
            value.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !trimmed.isEmpty, trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let number = normalized(trimmed)
        let digits = number.filter(\.isNumber).count
        guard (3...20).contains(digits), !number.dropFirst().contains("+"),
            !forMessage || !number.dropFirst().contains("#")
        else { return nil }
        return number
    }
    static func searchNumber(_ query: String) -> String {
        let number = PhoneNumberFormatting.withoutDisplayFormatting(
            query.trimmingCharacters(in: .whitespacesAndNewlines))
        return number == normalized(number) ? number : ""
    }
    static func matchesNumber(_ number: String, query: String) -> Bool {
        guard !query.isEmpty else { return false }
        return number.contains(query)
            || (query.hasPrefix("0") && number.hasPrefix("+82") && number.dropFirst(3).hasPrefix(query.dropFirst()))
    }
    static func matches(_ contact: ProductContact, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = searchNumber(query)
        return query.isEmpty || contact.name.localizedCaseInsensitiveContains(query)
            || matchesNumber(normalized(contact.number), query: number)
    }
}

struct LocalOutgoingMessage: Identifiable, Equatable {
    enum State: Equatable { case sending, checking, sent, delivered, failed }
    let id: String
    var threadID: String
    let number: String
    let body: String
    let timestamp: Int64
    let subscriptionID: String
    let attachmentName: String?
    var state: State = .sending
    var providerID: String?
    var providerPresent: Bool?
}
