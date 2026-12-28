import AndroidRelayCore
import Foundation

struct DoppRule: Codable, Equatable, Identifiable, Sendable {
    enum Action: String, CaseIterable, Codable {
        case collect, alert, brief, event, reminder
        var title: String {
            switch self {
            case .collect: L10n.render("모아두기")
            case .alert: L10n.render("확인할 알림으로 표시")
            case .brief: L10n.render("핵심 내용 요약")
            case .event: L10n.render("일정 초안 만들기")
            case .reminder: L10n.render("미리 알림 초안 만들기")
            }
        }
    }
    enum Cadence: String, CaseIterable, Codable { case now, hourly, daily }

    var id = UUID()
    var name = ""
    var enabled = true
    var package: String?
    var include = ""
    var exclude = ""
    var weekdays = Set(1...7)
    var start = 0
    var end = 0
    var interval = 0
    var cadence = Cadence.now
    var minuteOfDay = 18 * 60
    var action = Action.alert
    var instructions = ""
    var summaryAccount: UUID?
    var dismissAfterSaving = false

    var description: String {
        let when: String
        switch cadence {
        case .now: when = L10n.render("도착 즉시")
        case .hourly: when = L10n.render("매시 정각")
        case .daily: when = L10n.render("매일") + String(format: " %02d:%02d", minuteOfDay / 60, minuteOfDay % 60)
        }
        let rest = [
            action == .collect && !dismissAfterSaving ? nil : when, dismissAfterSaving ? L10n.render("폰에서도 지우기") : nil,
        ].compactMap { $0 }
        return ([action.title] + rest.map { $0.lowercased() }).joined(separator: ", ")
    }

    func summarizes(with account: UUID) -> Bool { enabled && action == .brief && summaryAccount == account }

    func hasSameBehavior(as other: DoppRule) -> Bool {
        var copy = self
        copy.name = other.name
        if start == end && other.start == other.end {
            copy.start = other.start
            copy.end = other.end
        }
        return copy == other
    }

    var isConfigured: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !weekdays.isEmpty
            && (!dismissAfterSaving || package != nil || !words(include).isEmpty)
    }

    private func words(_ input: String) -> [String] {
        input.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func matches(app: String, text: String, at date: Date, calendar: Calendar = .current) -> Bool {
        if let package, package != app { return false }
        return matcher()(text, calendar.dateComponents([.weekday, .hour, .minute], from: date))
    }

    fileprivate func matcher() -> (String, DateComponents) -> Bool {
        let required = words(include)
        let blocked = words(exclude)
        return { text, time in
            guard let hour = time.hour, let minute = time.minute, let day = time.weekday else { return false }
            let t = hour * 60 + minute
            if start < end && !(start..<end).contains(t) { return false }
            if start > end && t >= end && t < start { return false }
            guard weekdays.contains(start > end && t < end ? (day == 1 ? 7 : day - 1) : day) else { return false }
            return (required.isEmpty || required.contains(where: text.localizedCaseInsensitiveContains))
                && !blocked.contains(where: text.localizedCaseInsensitiveContains)
        }
    }

    func delivery(after date: Date, calendar: Calendar = .current) -> Date {
        var target = DateComponents()
        switch cadence {
        case .now: return date
        case .hourly: target.minute = 0
        case .daily:
            target.hour = minuteOfDay / 60
            target.minute = minuteOfDay % 60
        }
        return calendar.nextDate(after: date, matching: target, matchingPolicy: .nextTime) ?? date
    }
}

struct DoppNotice: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let ruleID: UUID
    let source: String
    let package: String
    let profile: String?
    let isCurrent: Bool?
    var app: String
    let title: String
    let body: String
    let isPublic: Bool
    let date: Date
    let announce: Bool
    var due: Date?
    var summary: String?
    var summarySources: [UUID]?
    var summarizedOnMac: Bool?
    var seen = false
    var savedAs: DoppRule.Action?
    var cleared = false
    var conversation: Bool?

    static func fingerprint(_ item: AndroidNotificationSnapshot) -> String {
        NotificationRetentionContract.hash(item.id + "\0" + item.seenRevision + "\0" + item.packageName)
    }

    private static let sensitive = try! NSRegularExpression(
        pattern:
            #"(?i)인증\s*(?:번[호]?|코드)|보안\s*코드|일회용\s*비밀|인증용|비밀번호|\b(?:otp|2fa|passcode|password|(?:verification|security|login|one[- ]time) code)\b"#
    )

    private static let statusCategories: Set<String> = [
        "alarm", "call", "progress", "service", "status", "sys", "navigation", "stopwatch", "location_sharing",
        "workout",
    ]

    static func eligible(_ n: AndroidNotificationSnapshot, memory: DoppMemory = DoppMemory()) -> Bool {
        guard n.hasMediaSession != true, n.category != "transport", memory.allows(NotificationSource(n)),
            n.fieldsV2?.visibility != .secret, !n.isContinuousStatus,
            n.fieldsV2?.localOnly != true, n.packageName != RelayIdentity.current.companionPackage,
            NotificationRoute.resolve(n) != .calls, !NotificationListSnapshot.isRetainedStatus(n)
        else { return false }
        let text = n.title + "\n" + n.body
        if !n.doppConversation, let category = n.category, statusCategories.contains(category),
            memory.appForNotice(n.packageName, n.sourceProfileID, n.sourceIsCurrentProfile)?.choice == nil
        {
            return false
        }
        return sensitive.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil
    }
}

extension AndroidNotificationSnapshot {
    var doppConversation: Bool { hasMessages == true || category == "msg" || replyAction != nil }

    var asPosted: AndroidNotificationSnapshot {
        AndroidNotificationSnapshot(
            id: id, packageName: packageName, appName: appName, title: title, body: body,
            postedAtEpochMilliseconds: postedAtEpochMilliseconds, isClearable: isClearable,
            actions: category == "msg" ? [AndroidNotificationAction(id: "", kind: "reply")] : [], isOngoing: isOngoing,
            usesChronometer: usesChronometer, fieldsV2: fieldsV2, groupAlertBehavior: groupAlertBehavior,
            sourceProfileID: sourceProfileID,
            sourceIsCurrentProfile: sourceIsCurrentProfile, sourceProfileKind: sourceProfileKind, category: category,
            hasMessages: hasMessages, appPart: appPart,
            hasMediaSession: hasMediaSession, hiddenByAndroid: hiddenByAndroid)
    }
}

struct DoppRuleBook: Codable, Equatable, Sendable {
    let device: String
    var rules: [DoppRule] = []
    var items: [DoppNotice] = []
    var keepDays = 7
    var olderItems: UUID?
    var olderGone: [UUID]?
    var olderRead: Int?
    var auto: DoppAutoState?

    mutating func save(_ rule: DoppRule) {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else {
            rules.append(rule)
            return
        }
        if !rules[index].hasSameBehavior(as: rule) {
            for i in items.indices where items[i].ruleID == rule.id { items[i].due = nil }
        }
        rules[index] = rule
    }

    mutating func prune(at now: Date) -> Bool {
        let count = items.count
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86400)
        items.removeAll { $0.date <= cutoff }
        var changed = count != items.count
        if let auto, !items.isEmpty {
            let silent = Set(auto.sorted.compactMap { $0.kind.silent ? $0.source : nil })
            for i in items.indices where items[i].due != nil && silent.contains(items[i].source) {
                items[i].due = nil
                changed = true
            }
        }
        return changed
    }

    mutating func rescheduleUpcoming(after now: Date, calendar: Calendar) -> Bool {
        let pending = Set(items.compactMap { ($0.due ?? .distantPast) > now ? $0.ruleID : nil })
        guard !pending.isEmpty else { return false }
        var next = [UUID: Date]()
        for rule in rules where rule.enabled && rule.cadence != .now && pending.contains(rule.id) {
            next[rule.id] = rule.delivery(after: now, calendar: calendar)
        }
        var changed = false
        for i in items.indices {
            guard let due = items[i].due, due > now, let date = next[items[i].ruleID], date != due else { continue }
            items[i].due = date
            changed = true
        }
        return changed
    }

    mutating func collect(
        _ incoming: [AndroidNotificationSnapshot], now: Date, onArrival: [DoppRule]? = nil,
        calendar: Calendar = .current,
        threads: [AndroidMessageThread] = []
    ) {
        let active = rules.filter { rule in
            rule.enabled && (onArrival?.contains(where: { $0.hasSameBehavior(as: rule) }) ?? true)
        }.map { ($0, $0.matcher()) }
        guard !active.isEmpty else { return }
        var seen = [UUID: Set<String>]()
        var previous = [UUID: Date]()
        for item in items {
            seen[item.ruleID, default: []].insert(item.source)
            if item.announce && previous[item.ruleID] == nil { previous[item.ruleID] = item.date }
        }
        var additions = [DoppNotice]()
        let memory = auto?.memory ?? DoppMemory()
        let decisions = Dictionary(
            (auto?.sorted ?? []).map { ($0.source, $0.kind.silent) }, uniquingKeysWith: { a, _ in a })
        for n in incoming.reversed() where DoppNotice.eligible(n, memory: memory) {
            let source = DoppNotice.fingerprint(n)
            if decisions[source] ?? (DoppScreening(DoppIncoming(n), memory: memory, threads: threads).direct != .real) {
                continue
            }
            let date = Date(timeIntervalSince1970: Double(n.postedAtEpochMilliseconds) / 1000)
            let time = calendar.dateComponents([.weekday, .hour, .minute], from: date)
            let text = n.title + "\n" + n.body
            for (rule, matches) in active {
                guard rule.package == nil || rule.package == n.packageName,
                    seen[rule.id]?.contains(source) != true, matches(text, time)
                else { continue }
                seen[rule.id, default: []].insert(source)
                let quiet =
                    rule.interval > 0
                    && previous[rule.id].map { date.timeIntervalSince($0) < Double(rule.interval * 60) } == true
                let announce = rule.action != .collect && !quiet
                if announce { previous[rule.id] = date }
                let due =
                    announce || rule.dismissAfterSaving || rule.action == .brief
                    ? rule.delivery(after: now, calendar: calendar) : nil
                additions.append(
                    DoppNotice(
                        id: UUID(), ruleID: rule.id, source: source, package: n.packageName,
                        profile: n.sourceProfileID, isCurrent: n.sourceIsCurrentProfile, app: n.appName,
                        title: n.title, body: n.body,
                        isPublic: n.fieldsV2?.visibility == .public, date: date, announce: announce, due: due,
                        conversation: n.doppConversation))
            }
        }
        if !additions.isEmpty { items.insert(contentsOf: additions.reversed(), at: 0) }
    }
}
