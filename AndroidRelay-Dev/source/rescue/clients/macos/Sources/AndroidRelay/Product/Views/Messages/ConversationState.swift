import AndroidRelayCore
import Foundation

struct ConversationDraft<Attachment> {
    var text = ""
    var attachment: Attachment?
    var subscriptionID = ""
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
        guard let marker = threads[device]?[thread.id]?.timestamp else { return .unseen }
        if let incoming = thread.newestIncomingAtEpochMilliseconds { return incoming > marker ? .unseen : .seen }
        return thread.updatedAtEpochMilliseconds > marker ? .uncertain : .seen
    }
    mutating func markSeen(_ thread: AndroidMessageThread, device: String) {
        threads[device, default: [:]][thread.id] = Thread(
            timestamp: thread.updatedAtEpochMilliseconds, unread: thread.unreadCount)
    }
    mutating func reconcile(_ snapshots: [AndroidMessageThread], device: String) {
        for thread in snapshots {
            if var seen = threads[device]?[thread.id], thread.unreadCount < seen.unread {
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
    static func resolve(shift: Bool, hasMarkedText: Bool) -> Self {
        if hasMarkedText { return .inputMethod }
        return shift ? .newline : .send
    }
}

enum VerificationCodeDetector {
    private static let number = try! NSRegularExpression(pattern: #"(?<![0-9A-Za-z])([0-9]{4,8})(?![0-9A-Za-z])"#)
    private static let cue = try! NSRegularExpression(
        pattern: #"인증(?:번호|\s*코드)?|확인\s*코드|verification\s+code|security\s+code|\bcode\b|\bOTP\b"#,
        options: .caseInsensitive)
    private static let maximumCueDistance = 24
    static func codes(in text: String) -> [String] {
        let source = text as NSString
        let range = NSRange(location: 0, length: source.length)
        let cues = cue.matches(in: text, range: range)
        var found: [String] = []
        for match in number.matches(in: text, range: range) {
            let token = match.range(at: 1)
            let before =
                token.location > 0 ? source.substring(with: NSRange(location: token.location - 1, length: 1)) : ""
            let after =
                NSMaxRange(token) < source.length
                ? source.substring(with: NSRange(location: NSMaxRange(token), length: 1)) : ""
            if ["-", "+", "/", ","].contains(before) || ["-", "/", ","].contains(after) { continue }
            let isNear = cues.contains { marker in
                let start = min(NSMaxRange(marker.range), NSMaxRange(token))
                let end = max(marker.range.location, token.location)
                guard end >= start, end - start <= maximumCueDistance else { return false }
                let between = source.substring(with: NSRange(location: start, length: end - start))
                return between.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?\n")) == nil
                    && between.rangeOfCharacter(from: .decimalDigits) == nil
            }
            let value = source.substring(with: token)
            if isNear, !found.contains(value) { found.append(value) }
        }
        return found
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
        let allowed = CharacterSet(charactersIn: forMessage ? "+0123456789" : "+0123456789*#")
        let trimmed = PhoneNumberFormatting.withoutDisplayFormatting(
            value.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !trimmed.isEmpty, trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let number = normalized(trimmed)
        let digits = number.filter(\.isNumber).count
        guard (3...20).contains(digits), !number.dropFirst().contains("+") else { return nil }
        return number
    }
    static func matches(_ contact: ProductContact, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || contact.name.localizedCaseInsensitiveContains(query)
            || (!normalized(query).isEmpty && normalized(contact.number).contains(normalized(query)))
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
}
