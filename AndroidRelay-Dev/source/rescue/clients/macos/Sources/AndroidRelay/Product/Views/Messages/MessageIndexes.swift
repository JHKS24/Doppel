import AndroidRelayCore
import Foundation

struct MessageThreadEntry: Identifiable {
  let thread: AndroidMessageThread
  let normalizedAddress: String
  let code: String?
  var id: String { thread.id }
}

final class MessageThreadIndex {
  private var entries: [MessageThreadEntry] = []
  private var cachedQuery: String?
  private var cachedUnreadOnly = false
  private var cachedDevice: String?
  private var cachedLocale: String?
  private var result: [MessageThreadEntry] = []

  func update(_ threads: [AndroidMessageThread]) {
    let previous = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    entries = threads.map { thread in
      if let entry = previous[thread.id], entry.thread == thread { return entry }
      return MessageThreadEntry(thread: thread, normalizedAddress: PhoneRecipient.normalized(thread.address),
        code: VerificationCodeDetector.codes(in: thread.lastMessage).first)
    }
    result = []
    invalidateUnread()
  }
  func invalidateUnread() { cachedQuery = nil }
  func filtered(query: String, unreadOnly: Bool, device: String?, seen: PhoneSeenState) -> [MessageThreadEntry] {
    let locale = Locale.current.identifier
    if cachedQuery == query, cachedUnreadOnly == unreadOnly, cachedDevice == device, cachedLocale == locale { return result }
    let numberQuery = PhoneRecipient.normalized(query)
    let addressQuery = numberQuery.isEmpty ? query : numberQuery
    result = entries.filter { entry in
      (!unreadOnly || (device != nil && entry.thread.unreadCount > 0))
        && (query.isEmpty || entry.thread.displayName.localizedCaseInsensitiveContains(query)
          || entry.normalizedAddress.contains(addressQuery)
          || entry.thread.lastMessage.localizedCaseInsensitiveContains(query))
    }
    cachedQuery = query; cachedUnreadOnly = unreadOnly; cachedDevice = device; cachedLocale = locale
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
  func invalidate() { valid = false; rows = [] }
  func snapshot(messages: [AndroidTextMessage], outgoing: [LocalOutgoingMessage],
    threadID: String, calendar: Calendar = .current) -> [MessageHistoryRow] {
    if valid, self.threadID == threadID, self.calendar == calendar { return rows }
    let local = outgoing.filter { $0.threadID == threadID }
    let byProvider = Dictionary(local.compactMap { item in item.providerID.map { ($0, item) } },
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
        next.append(MessageHistoryRow(id: "provider:" + message.id, message: message, local: byProvider[message.id],
          timestamp: message.sentAtEpochMilliseconds, startsDay: startsDay,
          codes: VerificationCodeDetector.codes(in: message.body), attachments: (message.attachments ?? []).uniqueIdentities()))
      case .local(let item):
        next.append(MessageHistoryRow(id: "local:" + item.id, message: nil, local: item, timestamp: item.timestamp,
          startsDay: startsDay, codes: [], attachments: []))
      }
      previous = entry.timestamp
    }
    self.threadID = threadID; self.calendar = calendar; rows = next; valid = true
    return rows
  }
}

enum MessageReceiptRetention {
  static func retained(_ items: [LocalOutgoingMessage], limit: Int = MessagePolicy.confirmedReceiptLimit) -> [LocalOutgoingMessage] {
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
    return Array(contacts.lazy.filter {
      $0.name.localizedCaseInsensitiveContains(query)
        || (!number.isEmpty && PhoneRecipient.normalized($0.number).contains(number))
    }.prefix(MessagePolicy.recipientSuggestionLimit))
  }
}
