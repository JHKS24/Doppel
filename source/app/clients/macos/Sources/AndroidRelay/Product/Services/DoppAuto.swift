import AndroidRelayCore
import CryptoKit
import Foundation

enum DoppKind: String, Codable, CaseIterable, Sendable {
    case appointment, deadline, changed, cancelled, question, update, promotion, chatter, spam

    var silent: Bool { self == .promotion || self == .spam }
}

enum DoppSpamReason: String, Codable, Sendable {
    case gambling, loans, investment, jobs, prize, family, notice, overseas, manual

    var title: String { title(L10n.language) }

    func title(_ language: AppLanguage) -> String {
        switch self {
        case .gambling: L10n.render("도박 권유", language: language)
        case .loans: L10n.render("대출 권유", language: language)
        case .investment: L10n.render("투자 권유", language: language)
        case .jobs: L10n.render("알바 권유", language: language)
        case .prize: L10n.render("가짜 당첨", language: language)
        case .family: L10n.render("가족 사칭", language: language)
        case .notice: L10n.render("가짜 안내", language: language)
        case .overseas: L10n.render("모르는 해외 번호", language: language)
        case .manual: L10n.render("직접 옮김", language: language)
        }
    }
}

struct DoppReading: Equatable, Sendable {
    var kind: DoppKind
    var title: String
}

struct DoppReminderAnswer: Sendable {
    let person: String
    let remind: Bool
}

protocol DoppNoticeReader: Sendable {
    @MainActor var availabilityIssue: String? { get }
    func wanted(owner: String, group: Bool, writer: String, body: String) async throws -> Bool
    func reminder(owner: String, app: String, writer: String, body: String) async throws -> DoppReminderAnswer
    func verdict(app: String, sender: String, body: String, source: DoppSender) async throws -> DoppVerdict?
    func read(app: String, sender: String, body: String, part: String?) async throws -> DoppReading
}

extension DoppNoticeReader {
    @MainActor var availabilityIssue: String? { nil }
}

enum DoppReminderStatus: Equatable, Sendable { case open, completed, missing, unavailable }
typealias DoppReminderTime = (due: Date, hasTime: Bool, alarm: Date?)

struct DoppReminderRecord {
    var time: DoppReminderTime?
    var completed: Bool
    var completedAt: Date?
    var modified: Date?
    var written: DoppAutoEntry.Schedule?
    var pickedAt: Date?
}

@MainActor protocol DoppReminderStore: AnyObject {
    func requestAccess() async throws -> Bool
    func add(title: String, notes: String, due: Date, hasTime: Bool, alarm: Date) throws -> String
    func status(_ id: String) -> DoppReminderStatus
    var authorized: Bool { get }
    var needsAccessDecision: Bool { get }
    func time(_ id: String) -> DoppReminderTime?
    func record(_ id: String) -> DoppReminderRecord?
    func putBack(_ id: String?, title: String, notes: String, due: Date, hasTime: Bool, alarm: Date?) throws -> String
    func move(_ id: String, due: Date, hasTime: Bool, alarm: Date) throws
    func move(_ id: String, due: Date, hasTime: Bool, alarm: Date, schedule: DoppAutoEntry.Schedule?, pickedAt: Date?)
        throws
    func setCompleted(_ id: String, _ done: Bool) throws
    func remove(_ id: String) throws
    func owns(_ id: String) -> Bool
    func matches(_ id: String, title: String, notes: (String) -> Bool) -> Bool
}

extension DoppReminderStore {
    var needsAccessDecision: Bool { false }
    func owns(_ id: String) -> Bool { true }
    func matches(_ id: String, title: String, notes: (String) -> Bool) -> Bool { false }

    func record(_ id: String) -> DoppReminderRecord? {
        if let time = time(id) { return .init(time: time, completed: false) }
        return status(id) == .completed ? .init(completed: true) : nil
    }

    func move(_ id: String, due: Date, hasTime: Bool, alarm: Date, schedule: DoppAutoEntry.Schedule?, pickedAt: Date?)
        throws
    {
        try move(id, due: due, hasTime: hasTime, alarm: alarm)
    }

    func putBack(_ id: String?, title: String, notes: String, due: Date, hasTime: Bool, alarm: Date?) throws -> String {
        guard let id else {
            return try add(title: title, notes: notes, due: due, hasTime: hasTime, alarm: alarm ?? due)
        }
        if status(id) == .completed {
            try setCompleted(id, false)
        } else {
            try move(id, due: due, hasTime: hasTime, alarm: alarm ?? due)
        }
        return id
    }

    func accessForDopp(_ diagnostics: ProductDiagnostics) async -> Bool {
        do {
            if try await requestAccess() { return true }
            diagnostics.recordDopp(.access)
        } catch {
            diagnostics.recordDopp(.access, error: error)
        }
        return false
    }
}

struct DoppIncoming: Equatable, Sendable {
    var source: String
    var package: String
    var profile: String?
    var isCurrent: Bool?
    var app: String
    var sender: String
    var body: String
    var date: Date
    var conversation = true

    init(
        source: String, package: String, app: String, sender: String, body: String, date: Date,
        conversation: Bool = true,
        profile: String? = nil, isCurrent: Bool? = nil
    ) {
        self.profile = profile
        self.isCurrent = isCurrent
        self.conversation = conversation
        self.source = source
        self.package = package
        self.app = app
        self.sender = sender
        self.body = body
        self.date = date
    }

    init(_ n: AndroidNotificationSnapshot) {
        self.init(
            source: DoppNotice.fingerprint(n), package: n.packageName, app: n.appName,
            sender: String(n.title.prefix(128)),
            body: n.body, date: Date(timeIntervalSince1970: Double(n.postedAtEpochMilliseconds) / 1000),
            conversation: n.doppConversation, profile: n.sourceProfileID, isCurrent: n.sourceIsCurrentProfile)
    }

    var automated: Bool {
        DoppNames.assistants.contains(package.lowercased()) || (conversation && DoppNames.sameApp(app, sender: sender))
    }

    var alreadyScheduled: Bool {
        let name = app.lowercased().filter { $0.isLetter || $0.isNumber }
        return [
            "com.android.calendar", "com.google.android.calendar", "com.samsung.android.calendar",
            "com.samsung.android.app.reminder", "com.google.android.apps.tasks", "com.microsoft.todos", "com.todoist",
        ].contains(package)
            || ["캘린더", "달력", "미리알림", "리마인더", "할일", "calendar", "reminder"].contains(where: name.contains)
            || ["todo", "tasks"].contains(where: { name.hasPrefix($0) || name.hasSuffix($0) })
    }

    var isEmpty: Bool {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = app.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty { return true }
        return !name.isEmpty && body == name && (title.isEmpty || title == name)
    }
}

struct DoppAutoEntry: Codable, Equatable, Identifiable, Sendable {
    struct Previous: Codable, Equatable, Hashable, Sendable {
        let due: Date
        let hasTime: Bool
        let changedAt: Date
        var allDayTime: Date?
    }

    struct Ending: Codable, Equatable, Sendable {
        let at: Date
        let completed: Bool
        let alarm: Date?
    }

    struct ChatUndo: Codable, Equatable, Sendable {
        let id: UUID
        let due: Date
        let hasTime: Bool
        let guessed: Bool
        let alarm: Date?
        let schedule: Schedule?
    }

    struct Schedule: Codable, Equatable, Sendable {
        let advance: Int
        let alarm: Date
        let allDayTime: Date?

        static func make(_ minutes: Int, due: Date, allDayTime: Date?, now: Date) -> Self {
            let onTime = allDayTime ?? due
            let early = onTime.addingTimeInterval(-Double(minutes) * 60)
            return .init(advance: minutes, alarm: early > now ? early : onTime, allDayTime: allDayTime)
        }
    }

    enum Outcome: String, Codable, Sendable {
        case added, moved, completed, listed, question

        var undoTitle: LocalizedContent {
            switch self {
            case .added: "미리 알림 삭제"
            case .moved: "원래 시각으로"
            case .completed: "완료 취소"
            case .listed, .question: "목록에서 지우기"
            }
        }
    }
    var id = UUID()
    var source: String
    var package: String
    var profile: String?
    var isCurrent: Bool?
    var app: String
    var sender: String
    var title: String
    var kind: DoppKind
    var outcome: Outcome
    var due: Date?
    var hasTime = false
    var guessed = false
    var reminder: String?
    var target: UUID?
    var previousDue: Date?
    var previousHasTime: Bool?
    var undone = false
    var date: Date
    var joined: String?
    var speaker: String?
    var travel: Int?
    var exact: Bool?
    var written: String?
    var schedule: Schedule?
    var pickedAt: Date?
    var previous: [Previous]?
    var noticeAt: Date?
    var ending: Ending?
    var restoredAt: Date?
    var chatUndo: ChatUndo?

    var usesExactTime: Bool { package == DoppDecider.chatPackage || exact == true }

    func advance(for alarm: Date?) -> Int? {
        if let schedule { return schedule.advance }
        guard package == DoppDecider.chatPackage, hasTime, let due, let alarm, alarm < due else { return nil }
        let minutes = Int((due.timeIntervalSince(alarm) / 60).rounded())
        return (1...1440).contains(minutes) ? minutes : nil
    }

    func sameRoom(as other: Self) -> Bool {
        package == other.package && profile == other.profile && sender == other.sender
    }

    func earlier(at now: Date) -> [Previous] {
        guard let previous else { return [] }
        let cutoff = DoppSortedNotice.cutoff(now)
        return previous.filter { $0.changedAt > cutoff }
    }

    func recoverable(at now: Date) -> Bool {
        guard let ending else { return false }
        return ending.at > DoppSortedNotice.cutoff(now)
    }

    var restoredPast: Bool {
        guard let restoredAt, let due else { return false }
        return hasTime ? due <= restoredAt : due < Calendar.current.startOfDay(for: restoredAt)
    }

    func allDayAlarm(on day: Date, alarm: Date?, calendar: Calendar) -> Date {
        let clock = schedule?.allDayTime ?? (hasTime ? nil : alarm)
        if let clock, calendar.isDate(clock, inSameDayAs: day) { return clock }
        return calendar.date(
            bySettingHour: clock.map { calendar.component(.hour, from: $0) } ?? DoppRings.morningHour,
            minute: clock.map { calendar.component(.minute, from: $0) } ?? 0, second: 0, of: day) ?? day
    }

    mutating func rememberTime(before date: Date, timed: Bool, at now: Date, alarm: Date? = nil) {
        guard let due, due != date || timed != hasTime else { return }
        let old = Previous(
            due: due, hasTime: hasTime, changedAt: now, allDayTime: hasTime ? nil : schedule?.allDayTime ?? alarm)
        previous = [old] + Array(earlier(at: now).prefix(4))
        restoredAt = nil
    }

    @discardableResult mutating func use(
        _ time: DoppReminderTime, changedAt: Date? = nil, calendar: Calendar = .current,
        written: Schedule? = nil
    ) -> DoppReminderTime {
        let moved =
            hasTime != time.hasTime
            || (due != time.due
                && due.map {
                    !calendar.isDate($0, equalTo: time.due, toGranularity: hasTime ? .minute : .day)
                } != false)
        let silent = time.alarm == nil && restoredPast
        if moved {
            if let changedAt { rememberTime(before: time.due, timed: time.hasTime, at: changedAt) }
            guessed = false
            if outcome == .added && hasTime && time.hasTime && time.alarm != nil { previousDue = due }
        }
        if let written, moved || schedule != written {
            schedule = written
            pickedAt = changedAt
            chatUndo = nil
        } else if let old = schedule, moved || time.alarm != old.alarm {
            let allDay = time.hasTime ? nil : allDayAlarm(on: time.due, alarm: time.alarm, calendar: calendar)
            if moved && (time.alarm == old.alarm || silent) {
                schedule = .make(old.advance, due: time.due, allDayTime: allDay, now: changedAt ?? .distantPast)
            } else if let alarm = time.alarm {
                let advance = Int(((allDay ?? time.due).timeIntervalSince(alarm) / 60).rounded())
                schedule = .init(advance: max(0, advance), alarm: alarm, allDayTime: allDay)
            } else if !restoredPast || moved {
                schedule = .make(0, due: time.due, allDayTime: allDay, now: .distantPast)
            }
            if let changedAt, moved || schedule != old {
                pickedAt = changedAt
                chatUndo = nil
            }
        } else if moved, let changedAt {
            pickedAt = changedAt
            chatUndo = nil
        }
        if moved { due = time.due }
        hasTime = time.hasTime
        return (due ?? time.due, time.hasTime, schedule?.alarm ?? time.alarm)
    }

    @discardableResult mutating func use(_ record: DoppReminderRecord, now: Date, calendar: Calendar)
        -> DoppReminderTime?
    {
        guard var time = record.time else { return nil }
        if record.completed && time.alarm == nil { time.alarm = schedule?.alarm }
        if schedule != nil && pickedAt == nil { pickedAt = record.pickedAt ?? record.modified }
        let last = (record.pickedAt ?? .distantPast) < (pickedAt ?? .distantPast) ? nil : record.written
        return use(
            time, changedAt: (last == nil ? record.modified : record.pickedAt) ?? now, calendar: calendar, written: last
        )
    }

    var asksTime: Bool { outcome == .listed && !undone && due == nil && reminder == nil }

    var takesTime: Bool { outcome == .listed && !undone && reminder == nil }

    func canRemind(at now: Date, calendar: Calendar = .current, fromPhone: Bool = false) -> Bool {
        guard outcome == .question, !undone, let due else { return false }
        return fromPhone || due > now || (!hasTime && calendar.isDate(due, inSameDayAs: now))
    }
}

enum DoppChatResult: Equatable, Sendable {
    case added(DoppAutoEntry), existing(DoppAutoEntry), noAccess, noPhone, notSaved
    case edited(DoppAutoEntry, UUID), choose([DoppAutoEntry]), missing, past, moveFailed
}

struct DoppAutoState: Codable, Equatable, Sendable {
    func recent(at now: Date) -> [DoppAutoEntry] {
        entries.filter { $0.recoverable(at: now) }.sorted {
            ($0.ending?.at ?? .distantPast) > ($1.ending?.at ?? .distantPast)
        }
    }

    func forAlerts(automatic: Bool, includeScheduled: Bool = false) -> Self {
        if automatic { return self }
        var selected = entries.filter { $0.travel != nil || (includeScheduled && $0.schedule != nil) }
        for i in selected.indices { selected[i].exact = true }
        return Self(entries: selected)
    }

    func scheduled(_ read: (String) -> DoppReminderTime?) -> (Self, [String: Date]) {
        var state = self
        var alarms = [String: Date]()
        for i in entries.indices where entries[i].outcome == .added && !entries[i].undone {
            guard let id = entries[i].reminder, let time = read(id) else { continue }
            let current = state.entries[i].use(time)
            alarms[id] = current.alarm ?? current.due
        }
        return (state, alarms)
    }

    var entries: [DoppAutoEntry] = []
    var read: [String] = []
    var readCount = 0
    var promotions = 0
    var digestDay: String?
    var sorted: [DoppSortedNotice] = []
    var personalMessages = true
    var appNoticesReviewed = true
    var undatedPlansReviewed = true
    var memory = DoppMemory()
    var lastTravel: Int?
    var ringPlan: DoppRingPlan?
    var ringTimeZone: TimeZone?

    mutating func rememberRings(_ plan: DoppRingPlan, in zone: TimeZone) {
        if ringPlan == nil { ringPlan = plan }
        if ringTimeZone == nil { ringTimeZone = zone }
    }

    mutating func seeEntry(_ id: UUID) {
        if let i = sorted.firstIndex(where: { $0.entry == id }) {
            sorted[i].seen = true
        } else if let entry = entries.first(where: { $0.id == id }),
            let i = sorted.firstIndex(where: { $0.source == entry.source })
        {
            sorted[i].seen = true
        }
    }
}

extension DoppAutoState {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([DoppAutoEntry].self, forKey: .entries) ?? []
        read = try c.decodeIfPresent([String].self, forKey: .read) ?? []
        readCount = try c.decodeIfPresent(Int.self, forKey: .readCount) ?? 0
        promotions = try c.decodeIfPresent(Int.self, forKey: .promotions) ?? 0
        digestDay = try c.decodeIfPresent(String.self, forKey: .digestDay)
        sorted = try c.decodeIfPresent([DoppSortedNotice].self, forKey: .sorted) ?? []
        personalMessages = try c.decodeIfPresent(Bool.self, forKey: .personalMessages) ?? false
        appNoticesReviewed = try c.decodeIfPresent(Bool.self, forKey: .appNoticesReviewed) ?? false
        undatedPlansReviewed = try c.decodeIfPresent(Bool.self, forKey: .undatedPlansReviewed) ?? false
        memory = try c.decodeIfPresent(DoppMemory.self, forKey: .memory) ?? DoppMemory()
        lastTravel = try c.decodeIfPresent(Int.self, forKey: .lastTravel)
        ringPlan = try c.decodeIfPresent(DoppRingPlan.self, forKey: .ringPlan)
        ringTimeZone = try c.decodeIfPresent(TimeZone.self, forKey: .ringTimeZone)
    }
}

struct DoppSortedNotice: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var source: String
    var package: String
    var profile: String?
    var isCurrent: Bool?
    var app: String
    var sender: String
    var kind: DoppKind
    var line: String
    var date: Date
    var entry: UUID?
    var who: String?
    var mine: Bool?
    var due: Date?
    var hasTime: Bool?
    var guessed: Bool?
    var keys: [String]?
    var call: String?
    var callText: String?
    var text: String?
    var person: String?
    var schedule: Bool?
    var calling: Bool?
    var related: String?
    var relatedDue: Date?
    var relatedHasTime: Bool?
    var spamReason: DoppSpamReason?
    var seen: Bool?
    var conversation: Bool?
    var removedEntries: [UUID]?

    var canMeet: Bool { calling == true && related != nil && relatedDue != nil }

    func upcoming(_ due: Date, hasTime: Bool?, now: Date, calendar: Calendar) -> Bool {
        let reference = max(now, date)
        return due >= (hasTime == true ? reference : calendar.startOfDay(for: reference))
    }

    nonisolated static let limit = 300
    nonisolated static let days = 7
    nonisolated static let lineLength = 80

    nonisolated static func line(_ body: String) -> String {
        let flat = body.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(DoppContext.scrubSecrets(flat).prefix(lineLength))
    }

    static func keep(_ list: [DoppSortedNotice], now: Date, memory: DoppMemory = .init(), calendar: Calendar = .current)
        -> [DoppSortedNotice]
    {
        let since = cutoff(now)
        return preferred(list.filter { $0.date >= since }, memory: memory, now: now, calendar: calendar)
    }

    static func cutoff(_ now: Date) -> Date {
        now.addingTimeInterval(-Double(days) * 86_400)
    }

    static func preferred(
        _ list: [DoppSortedNotice], memory: DoppMemory, now: Date, calendar: Calendar, maximum: Int? = nil
    ) -> [DoppSortedNotice] {
        let count = maximum ?? limit
        guard list.count > count else { return list }
        var priority = [Int]()
        var ordinary = [Int]()
        var quiet = [Int]()
        for (i, row) in list.enumerated() {
            if row.kind == .question || row.findsMe(in: memory) {
                priority.append(i)
            } else if row.kind.silent || row.kind == .chatter {
                quiet.append(i)
            } else {
                ordinary.append(i)
            }
        }
        let slots = maximum ?? max(limit, priority.count)
        let start = calendar.startOfDay(for: now)
        let rest = ordinary + quiet
        let today = rest.filter { list[$0].date >= start }
        let earlier = rest.filter { list[$0].date < start }
        return (priority + today + earlier).prefix(slots).sorted().map { list[$0] }
    }
}

enum DoppGroup: String, CaseIterable, Codable, Sendable {
    case plans, replies, news, chatter, ads, spam

    init(_ kind: DoppKind) {
        switch kind {
        case .appointment, .deadline, .changed, .cancelled: self = .plans
        case .question: self = .replies
        case .update: self = .news
        case .chatter: self = .chatter
        case .promotion: self = .ads
        case .spam: self = .spam
        }
    }

    var title: String {
        switch self {
        case .plans: L10n.render("일정")
        case .replies: L10n.render("답할 것")
        case .news: L10n.render("소식")
        case .chatter: L10n.render("잡담")
        case .ads: L10n.render("광고")
        case .spam: L10n.render("스팸")
        }
    }

    var folded: Bool { self == .chatter || self == .ads || self == .spam }

    nonisolated static let strength: [DoppKind] = [
        .appointment, .deadline, .changed, .cancelled, .question, .update, .chatter, .promotion, .spam,
    ]

    nonisolated static func stronger(_ a: DoppKind, _ b: DoppKind) -> Bool {
        (strength.firstIndex(of: a) ?? strength.count) < (strength.firstIndex(of: b) ?? strength.count)
    }

    nonisolated static func counts(_ list: [DoppSortedNotice], since: Date) -> [DoppGroup: Int] {
        var counts = [DoppGroup: Int]()
        for record in list where record.date >= since { counts[DoppGroup(record.kind), default: 0] += 1 }
        return counts
    }
}

@MainActor final class DoppDecider {
    nonisolated static let chatPackage = "dopp.chat"
    let reader: any DoppNoticeReader
    let store: any DoppReminderStore
    let calendar: Calendar
    let diagnostics: ProductDiagnostics
    var plan = DoppRingPlan()
    var messageThreads: [AndroidMessageThread] = []
    private(set) var failure: DoppNoticeFailure?
    private(set) var unsaved: DoppNoticeFailure?

    init(
        reader: any DoppNoticeReader, store: any DoppReminderStore, calendar: Calendar = .current,
        diagnostics: ProductDiagnostics = .shared
    ) {
        self.reader = reader
        self.store = store
        self.calendar = calendar
        self.diagnostics = diagnostics
    }

    private func failed(_ code: DoppNoticeFailure, _ error: Error? = nil) {
        failure = diagnostics.recordDopp(code, error: error)
    }

    private func write<T>(_ operation: DoppNoticeFailure, _ action: () throws -> T) -> T? {
        do { return try action() } catch {
            failed(store.authorized ? operation : .access, error)
            unsaved = failure
            return nil
        }
    }

    func handle(_ n: DoppIncoming, state: inout DoppAutoState, now: Date, restoring: Bool = false) async
        -> [DoppAutoEntry]
    {
        guard state.memory.appForNotice(n.package, n.profile, n.isCurrent)?.priority != .excluded,
            !state.read.contains(n.source)
        else { return [] }
        let screening = DoppScreening(n, memory: state.memory, threads: messageThreads)
        let (speaker, rest) = screening.message
        let check: DoppScreening.Decision
        let readings: [(String, DoppReading)]
        do {
            (check, readings) = try await screening.read(using: reader, calendar: calendar, restoring: restoring)
        } catch {
            failed(error as? DoppNoticeFailure ?? .reading, error)
            return []
        }
        guard !Task.isCancelled else { return [] }
        state.read.append(n.source)
        if state.read.count > 1000 { state.read.removeFirst(state.read.count - 1000) }
        guard !n.isEmpty else { return [] }
        if !restoring && !state.sorted.contains(where: { $0.source == n.source }) { state.readCount += 1 }
        if readings.isEmpty {
            let kind: DoppKind
            var reason: DoppSpamReason?
            switch check {
            case .ad:
                kind = .promotion
                state.promotions += 1
            case .spam(let why):
                kind = .spam
                reason = why
            case .real: kind = n.automated ? .update : .chatter
            }
            record(n, kind: kind, entry: nil, state: &state, now: now, reason: reason, speaker: speaker)
            return []
        }
        var spoken = n
        spoken.body = rest
        let talk = DoppTalkContext(
            rest, speaker: speaker, sender: n.conversation ? n.sender : nil, memory: state.memory)
        let owner = state.memory.mine.joined(separator: ",")
        let writer = speaker ?? n.sender
        let personal = n.conversation && !talk.addressesReader
        if n.automated {
            record(spoken, kind: .update, entry: nil, state: &state, now: now, speaker: speaker)
            return []
        }
        if personal && talk.mine
            && readings.contains(where: { [.question, .appointment, .deadline].contains($0.1.kind) }),
            DoppWhen.clocks(rest).isEmpty
        {
            do {
                if try await reader.wanted(owner: owner, group: talk.group, writer: writer, body: rest) {
                    guard !Task.isCancelled else { return [] }
                    record(spoken, kind: .question, entry: nil, state: &state, now: now, talk: talk, calling: true)
                    return []
                }
            } catch { failed(.callQuestion, error) }
        }
        var made = [DoppAutoEntry]()
        var strongest: (kind: DoppKind, entry: UUID?, schedule: DoppAutoEntry?, person: String?)?
        for (text, reading) in readings {
            guard !Task.isCancelled else { return made }
            var kind = reading.kind
            var produced: DoppAutoEntry?
            var schedule: DoppAutoEntry?
            var person: String?
            var groupAdvice: (remind: Bool, other: String?)?
            if talk.group && (kind == .changed || kind == .cancelled) && !n.alreadyScheduled {
                groupAdvice = await reminderAdvice(
                    app: n.app, sender: n.sender, writer: writer, text: text, memory: state.memory,
                    changing: reading.title)
                guard !Task.isCancelled else { return made }
            }
            if groupAdvice?.other != nil || (!personal && kind == .question)
                || (n.alreadyScheduled && DoppGroup(kind) == .plans)
            {
                kind = .update
            } else if let draft = decide(reading, text: text, spoken, speaker: speaker, state: &state, now: now) {
                let undated = draft.outcome == .listed && draft.due == nil
                if draft.outcome == .added
                    && state.entries.contains(where: { item in
                        guard item.outcome == .added, item.sameRoom(as: draft),
                            item.title == draft.title
                                || (item.speaker == draft.speaker && Self.sameTask(item.title, draft.title))
                        else { return false }
                        if item.source == draft.source && item.schedule != nil { return true }
                        if reading.kind == .changed, let pickedAt = item.pickedAt, n.date < pickedAt { return true }
                        let current = item.undone ? nil : item.reminder.flatMap(store.time)
                        guard let start = current?.due ?? item.due, let due = draft.due,
                            (current?.hasTime ?? item.hasTime) == draft.hasTime,
                            calendar.isDate(start, equalTo: due, toGranularity: draft.hasTime ? .minute : .day)
                        else { return false }
                        return current != nil
                            || !state.entries.contains {
                                $0.outcome == .completed && !$0.undone && $0.target == item.id
                            }
                    })
                {
                    produced = nil
                } else if draft.outcome == .added
                    || (undated && n.conversation
                        && DoppWhen.writtenDays(text, base: n.date, calendar: calendar).isEmpty)
                    || (undated && DoppWhen.needsTime(text, base: n.date, calendar: calendar))
                {
                    let advice: (remind: Bool, other: String?)
                    if let groupAdvice {
                        advice = groupAdvice
                    } else {
                        advice = await reminderAdvice(
                            app: n.app, sender: n.sender, writer: writer, text: text, memory: state.memory)
                    }
                    guard !Task.isCancelled else { return made }
                    if !advice.remind {
                        kind = .update
                        if let other = advice.other, personal && draft.hasTime {
                            schedule = draft
                            person = other
                        }
                    } else {
                        produced = undated ? draft : add(draft, body: n.body, now: now)
                    }
                } else if !n.conversation && undated && [.appointment, .deadline, .changed].contains(kind) {
                    kind = .update
                } else {
                    produced = draft
                }
            }
            if let entry = produced {
                state.entries.insert(entry, at: 0)
                made.append(entry)
                kind = entry.kind
            }
            if strongest.map({ DoppGroup.stronger(kind, $0.kind) }) ?? true {
                strongest = (kind, produced?.id, schedule, person)
            }
        }
        if let strongest {
            record(
                spoken, kind: strongest.kind, entry: strongest.entry ?? made.first?.id, state: &state, now: now,
                talk: talk, schedule: strongest.schedule, person: strongest.person)
        }
        if state.entries.count > 300 {
            let linked = Set(state.sorted.compactMap(\.entry))
            var past = 0
            state.entries.removeAll { entry in
                if entry.recoverable(at: now) || !entry.earlier(at: now).isEmpty { return false }
                if entry.outcome == .question && linked.contains(entry.id) { return false }
                if entry.outcome == .added, !entry.undone, let due = entry.due,
                    future(.init(date: due, hasTime: entry.hasTime, guessed: entry.guessed), now)
                {
                    return false
                }
                if past >= 300, entry.outcome == .added, !entry.undone, let id = entry.reminder,
                    let time = store.time(id),
                    future(.init(date: time.due, hasTime: time.hasTime, guessed: false), now)
                {
                    return false
                }
                past += 1
                return past > 300
            }
        }
        return made
    }

    private func reminderAdvice(
        app: String, sender: String, writer: String, text: String, memory: DoppMemory, changing title: String? = nil
    ) async
        -> (remind: Bool, other: String?)
    {
        let answer: DoppReminderAnswer
        do {
            answer = try await reader.reminder(
                owner: memory.mine.joined(separator: ","), app: app, writer: writer, body: text)
        } catch {
            failed(.reminderQuestion, error)
            return (true, nil)
        }
        let byWriter = DoppNames.same(answer.person, "writer") || DoppNames.same(answer.person, writer)
        if let title, byWriter, Self.isOwnPlan(title, in: text, calendar: calendar) {
            return (false, answer.person.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if answer.isSomeoneElse(owner: memory.mine, sender: sender, writer: writer, text: text) {
            return (false, answer.person.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (answer.remind, nil)
    }

    nonisolated static func isOwnPlan(_ title: String, in text: String, calendar: Calendar) -> Bool {
        let clause = text.replacingOccurrences(
            of: #"(?i)^.*(?:때문에|관계로|사정으로|[가-힣]아서|[가-힣]어서|\bso\s+I\b)\s*"#,
            with: "", options: .regularExpression)
        let owner =
            #"(?<![가-힣])(?:제|내|저의|나의)\s++(?!(?:개인\s*)?사정|때문)|(?<!\bdue to |\bbecause of |\bat |\bin |\bfrom )\bmy\s+"#
        let matter = matterWords(title)
        let named = matter.contains { word in matterForms(word).contains { text.localizedCaseInsensitiveContains($0) } }
        let plans = matter.union(["약속", "일정", "예약", "appointment", "schedule"])
        var rest = clause[...]
        while let mine = rest.range(of: owner, options: [.regularExpression, .caseInsensitive]) {
            rest = rest[mine.upperBound...]
            let words = DoppWhen.withoutSchedule(String(rest), base: Date(), calendar: calendar).split(
                whereSeparator: \.isWhitespace)
            for word in words.prefix(3) {
                let forms = matterForms(word.trimmingCharacters(in: .punctuationCharacters).lowercased())
                if plans.contains(where: { plan in
                    forms.contains { $0.hasPrefix(plan) || (plan.count > 1 && $0.hasSuffix(plan)) }
                }) {
                    return true
                }
                if word.range(of: #"(?:에서|에게|으로|로|에|요|다|라)$|[.,!?]$"#, options: .regularExpression) != nil { break }
                if !named && !matter.isEmpty && word.contains(where: \.isLetter) { return true }
            }
        }
        return false
    }

    func reviewUndatedPlans(_ state: inout DoppAutoState, now: Date) async {
        guard !state.undatedPlansReviewed else { return }
        let cutoff = DoppSortedNotice.cutoff(now)
        for i in state.sorted.indices {
            let row = state.sorted[i]
            guard row.date >= cutoff, row.conversation == true, DoppGroup(row.kind) == .plans,
                let id = row.entry, let e = state.entries.first(where: { $0.id == id }),
                e.outcome == .listed, !e.undone, e.due == nil, e.reminder == nil,
                state.memory.appForNotice(row.package, row.profile, row.isCurrent)?.enabled != false
            else { continue }
            let text = row.text ?? row.line
            guard DoppWhen.writtenDays(text, base: row.date, calendar: calendar).isEmpty else { continue }
            let advice = await reminderAdvice(
                app: row.app, sender: row.sender, writer: row.author, text: text, memory: state.memory)
            guard !Task.isCancelled else { return }
            if !advice.remind {
                state.sorted[i].kind = .update
                state.sorted[i].entry = nil
                state.entries.removeAll { $0.id == id }
            }
        }
        state.undatedPlansReviewed = true
    }

    private func record(
        _ n: DoppIncoming, kind: DoppKind, entry: UUID?, state: inout DoppAutoState, now: Date,
        reason: DoppSpamReason? = nil, speaker: String? = nil, talk: DoppTalkContext? = nil, calling: Bool = false,
        schedule: DoppAutoEntry? = nil, person: String? = nil
    ) {
        let line = DoppSortedNotice.line(n.body)
        var record = DoppSortedNotice(
            source: n.source, package: n.package, profile: n.profile, isCurrent: n.isCurrent, app: n.app,
            sender: n.sender,
            kind: kind, line: line, date: n.date, entry: entry, conversation: n.conversation)
        record.spamReason = reason
        if let speaker { record.keys = ["s:" + speaker] }
        if let talk {
            record.who = talk.speaker
            record.mine = n.conversation && talk.mine && !talk.addressesReader
            record.keys = talk.keys.sorted()
            record.text = line
            if let schedule {
                record.schedule = true
                record.person = person
                record.due = schedule.due
                record.hasTime = schedule.hasTime
            }
            if calling {
                record.calling = true
                relate(&record, among: state.sorted, memory: state.memory, now: now)
            }
            if record.alerts(in: state.memory) {
                record.call = calling ? L10n.render("나를 찾는 메시지") : record.author
                record.callText = calling ? "\(record.author): \(line)" : line
            }
        }
        state.sorted = DoppSortedNotice.keep(
            [record] + state.sorted.filter { $0.source != n.source }, now: now, memory: state.memory, calendar: calendar
        )
        state.observeWriter(record)
        if record.schedule == true { relateCalls(&state, now: now) }
    }

    private func relateCalls(_ state: inout DoppAutoState, now: Date) {
        let schedules = state.sorted.filter { $0.schedule == true }
        for i in state.sorted.indices where state.sorted[i].calling == true {
            relate(&state.sorted[i], among: schedules, memory: state.memory, now: now)
        }
    }

    func relate(_ call: inout DoppSortedNotice, among records: [DoppSortedNotice], memory: DoppMemory, now: Date) {
        let found = records.filter { r in
            guard r.schedule == true, let due = r.due,
                call.upcoming(due, hasTime: r.hasTime, now: now, calendar: calendar),
                let person = r.person, r.package == call.package, r.profile == call.profile,
                r.sender == call.sender
            else { return false }
            if DoppNames.contains(person, in: call.text ?? call.line) || DoppNames.same(person, call.author) {
                return true
            }
            guard let known = memory.person(named: person) else { return false }
            return call.keys?.contains("p:" + known.id.uuidString) == true
        }
        let match = found.count == 1 ? found.first : nil
        call.related = match?.text ?? match?.line
        call.relatedDue = match?.due
        call.relatedHasTime = match?.hasTime
    }

    enum CorrectionResult: Sendable { case saved, undoFailed, readFailed, addFailed }

    private func reminderBody(_ entry: DoppAutoEntry, original: String) -> String {
        if let joined = entry.joined { return joined + "\n" + entry.title }
        return entry.kind == .question || entry.exact == true ? entry.title : original
    }

    private static func notes(_ entry: DoppAutoEntry, body: String) -> String {
        [entry.app, entry.sender, String(DoppContext.scrubSecrets(body).prefix(200))].filter { !$0.isEmpty }.joined(
            separator: "\n")
    }

    private static func mark(_ notes: String) -> String {
        SHA256.hash(data: Data(notes.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func unchanged(_ entry: DoppAutoEntry, reminder: String, body: String) -> Bool {
        guard let due = entry.due, let time = store.time(reminder), time.hasTime == entry.hasTime,
            calendar.isDate(time.due, equalTo: due, toGranularity: entry.hasTime ? .minute : .day), let at = time.alarm
        else { return false }
        let when = DoppWhen(date: due, hasTime: entry.hasTime, guessed: entry.guessed)
        guard abs(at.timeIntervalSince(alarm(entry, when, entry.date))) < 1 else { return false }
        let written = entry.written ?? Self.mark(Self.notes(entry, body: reminderBody(entry, original: body)))
        return store.matches(reminder, title: entry.title) { Self.mark($0) == written }
    }

    func correct(
        _ id: UUID, change: DoppCorrection.Change, original: DoppIncoming?, state: inout DoppAutoState,
        now: Date
    ) async -> CorrectionResult {
        guard let index = state.sorted.firstIndex(where: { $0.id == id }) else { return .readFailed }
        failure = nil
        let row = state.sorted[index]
        switch change {
        case .spam, .ad:
            let body = original?.body ?? (row.speaker.map { $0 + ": " } ?? "") + (row.text ?? row.line)
            var removed = row.removedEntries ?? []
            defer { if !removed.isEmpty { state.sorted[index].removedEntries = removed } }
            for i in state.entries.indices where state.entries[i].source == row.source && !state.entries[i].undone {
                let entry = state.entries[i]
                switch entry.outcome {
                case .added:
                    if let reminder = entry.reminder {
                        switch store.status(reminder) {
                        case .open:
                            if !unchanged(entry, reminder: reminder, body: body) {
                                state.entries[i].undone = true
                            }
                        case .missing, .completed: continue
                        case .unavailable:
                            failed(.access)
                            return .undoFailed
                        }
                    }
                case .question, .listed: break
                case .completed, .moved: continue
                }
                if !state.entries[i].undone {
                    guard undo(entry.id, state: &state, now: now) else { return .undoFailed }
                    state.entries[i].reminder = nil
                    state.entries[i].ending = nil
                }
                removed.append(entry.id)
            }
            let spam = change == .spam
            state.uncountWriter(row)
            state.sorted[index] = DoppSortedNotice(
                id: id, source: row.source, package: row.package, profile: row.profile,
                isCurrent: row.isCurrent, app: row.app, sender: row.sender, kind: spam ? .spam : .promotion,
                line: row.text ?? row.line,
                date: row.date, who: row.who, keys: row.speaker.map { ["s:" + $0] }, spamReason: spam ? .manual : nil,
                conversation: row.conversation)
            if row.schedule == true { relateCalls(&state, now: now) }
        case .notSpam, .notAd:
            let available = original.flatMap { min(row.date, $0.date) >= DoppSortedNotice.cutoff(now) ? $0 : nil }
            if let removed = row.removedEntries {
                for i in state.entries.indices where removed.contains(state.entries[i].id) && state.entries[i].undone {
                    var entry = state.entries[i]
                    if let reminder = entry.reminder, store.status(reminder) != .missing {
                        state.entries[i].undone = false
                        continue
                    }
                    guard let available else { continue }
                    entry.undone = false
                    if entry.outcome == .added, let due = entry.due {
                        entry.reminder = nil
                        if !future(.init(date: due, hasTime: entry.hasTime, guessed: entry.guessed), now) {
                            entry.outcome = .listed
                            entry.due = nil
                            entry.hasTime = false
                        } else if existing(entry, state: state, sameSender: true) == nil {
                            entry = add(entry, body: reminderBody(entry, original: available.body), now: now) ?? entry
                        } else {
                            continue
                        }
                    }
                    state.entries[i] = entry
                }
            }
            state.sorted[index].removedEntries = nil
            let saved = state.entries.first {
                $0.source == row.source && (!$0.undone || $0.outcome == .completed || $0.outcome == .moved)
            }
            if saved == nil, let original = available, row.removedEntries == nil {
                var next = state
                next.sorted.remove(at: index)
                next.read.removeAll { $0 == row.source }
                next.entries.removeAll { $0.source == row.source && $0.undone }
                _ = await handle(original, state: &next, now: now, restoring: true)
                guard next.sorted.first?.source == row.source else { return .readFailed }
                var restored = next.sorted.removeFirst()
                restored.id = id
                restored.call = nil
                restored.callText = nil
                next.sorted.insert(restored, at: min(index, next.sorted.count))
                state = next
            } else {
                state.sorted[index].kind = saved?.kind ?? .update
                state.sorted[index].entry = saved?.id
                state.sorted[index].spamReason = nil
                state.observeWriter(state.sorted[index])
            }
        }
        state.memory.correct(row, change: change, threads: messageThreads)
        return failure == .add || failure == .access ? .addFailed : .saved
    }

    func meet(_ id: UUID, at: Date, entry: UUID? = nil, fromPhone: Bool = false, state: inout DoppAutoState, now: Date)
        -> DoppAutoEntry?
    {
        guard fromPhone || at > now, let i = state.sorted.firstIndex(where: { $0.id == id }),
            state.sorted[i].calling == true,
            state.memory.appForNotice(state.sorted[i].package, state.sorted[i].profile, state.sorted[i].isCurrent)?
                .priority != .excluded,
            let related = state.sorted[i].related,
            state.sorted[i].entry.flatMap({ e in state.entries.first { $0.id == e && !$0.undone } }) == nil
        else { return nil }
        let r = state.sorted[i]
        var draft = DoppAutoEntry(
            source: r.source, package: r.package, profile: r.profile, isCurrent: r.isCurrent, app: r.app,
            sender: r.sender, title: r.text ?? r.line,
            kind: .appointment, outcome: .added, date: now, speaker: r.speaker)
        if let entry { draft.id = entry }
        draft.due = at
        draft.hasTime = true
        draft.guessed = false
        draft.joined = related
        guard let made = add(draft, body: [related, r.text ?? r.line].joined(separator: "\n"), now: now),
            made.reminder != nil
        else { return nil }
        state.entries.insert(made, at: 0)
        state.sorted[i].entry = made.id
        state.sorted[i].seen = true
        return made
    }

    func decide(
        _ reading: DoppReading, text original: String, _ n: DoppIncoming, speaker: String? = nil,
        state: inout DoppAutoState, now: Date
    ) -> DoppAutoEntry? {
        let kind = reading.kind
        let text = original
        let title = Self.title(reading.title, sender: n.sender, body: original, kind: kind, speaker: speaker)
        func entry(_ outcome: DoppAutoEntry.Outcome, _ when: DoppWhen?) -> DoppAutoEntry {
            DoppAutoEntry(
                source: n.source, package: n.package, profile: n.profile, isCurrent: n.isCurrent, app: n.app,
                sender: n.sender, title: title, kind: kind,
                outcome: outcome, due: when?.date, hasTime: when?.hasTime ?? false, guessed: when?.guessed ?? false,
                date: now, speaker: speaker)
        }
        switch kind {
        case .update, .chatter, .promotion, .spam:
            return nil
        case .question:
            let when = DoppWhen.resolve(text, base: n.date, calendar: calendar).flatMap {
                future($0, now) || pastDay($0, n.date) ? $0 : nil
            }
            return entry(.question, when)
        case .cancelled:
            guard let (i, time, _) = match(reading, text: text, n, state, speaker: speaker),
                let id = state.entries[i].reminder,
                n.date >= (state.entries[i].pickedAt ?? .distantPast),
                write(.complete, { try store.setCompleted(id, true) }) != nil
            else { return nil }
            state.entries[i].use(time, calendar: calendar)
            state.entries[i].ending = .init(at: now, completed: true, alarm: time.alarm)
            var done = entry(.completed, nil)
            done.title = state.entries[i].title
            done.due = time.due
            done.hasTime = time.hasTime
            done.reminder = id
            done.target = state.entries[i].id
            return done
        case .changed:
            let target = match(reading, text: text, n, state, speaker: speaker)
            if let target, n.date < (state.entries[target.index].pickedAt ?? .distantPast) { return nil }
            guard
                var when = DoppWhen.resolve(
                    text, base: n.date, calendar: calendar, changed: true, keeping: target?.time.due)
            else { return entry(.listed, nil) }
            if let (index, time, keepsTime) = target, time.hasTime && (!when.hasTime || keepsTime) {
                guard
                    let date = calendar.date(
                        bySettingHour: calendar.component(.hour, from: time.due),
                        minute: calendar.component(.minute, from: time.due), second: 0, of: when.date)
                else { return entry(.listed, nil) }
                when = DoppWhen(date: date, hasTime: true, guessed: state.entries[index].guessed)
            }
            guard future(when, now) else { return entry(.listed, nil) }
            if let (i, time, _) = target, let id = state.entries[i].reminder {
                if time.due == when.date && time.hasTime == when.hasTime { return nil }
                var old = state.entries[i]
                old.use(time, changedAt: now, calendar: calendar)
                old.pickedAt = state.entries[i].pickedAt
                guard let updated = move(old, from: time, to: when, advance: old.schedule?.advance, now: now) else {
                    return nil
                }
                state.entries[i] = updated
                state.entries[i].noticeAt = n.date
                var moved = entry(.moved, when)
                moved.title = old.title
                moved.reminder = id
                moved.target = old.id
                moved.previousDue = time.due
                moved.previousHasTime = time.hasTime
                return moved
            }
            guard when.hasTime else { return entry(.listed, when) }
            return entry(.added, when)
        case .appointment, .deadline:
            let date =
                kind == .deadline
                ? DoppWhen.deadline(text, base: n.date, calendar: calendar)
                : DoppWhen.resolve(text, base: n.date, calendar: calendar)
            guard let when = date, future(when, now) else {
                return entry(.listed, nil)
            }
            return entry(.added, when)
        }
    }

    func add(_ draft: DoppAutoEntry, body: String, now: Date, ringAt: Date? = nil) -> DoppAutoEntry? {
        guard let due = draft.due else { return nil }
        var made = draft
        made.date = now
        let notes = Self.notes(draft, body: body)
        let when = DoppWhen(date: due, hasTime: draft.hasTime, guessed: draft.guessed)
        guard
            let id = write(
                .add,
                {
                    try store.add(
                        title: draft.title, notes: notes, due: due, hasTime: draft.hasTime,
                        alarm: ringAt ?? alarm(made, when, now))
                })
        else {
            made.outcome = .listed
            return made
        }
        made.reminder = id
        made.written = Self.mark(notes)
        return made
    }

    func existing(_ draft: DoppAutoEntry, state: DoppAutoState, sameSender: Bool) -> DoppAutoEntry? {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let due = draft.due else { return nil }
        for var e in state.entries where e.outcome == .added && !e.undone {
            guard e.title.trimmingCharacters(in: .whitespacesAndNewlines) == title,
                !sameSender || e.sameRoom(as: draft),
                let r = e.reminder, let time = store.time(r), time.hasTime == draft.hasTime,
                calendar.isDate(time.due, equalTo: due, toGranularity: draft.hasTime ? .minute : .day)
            else { continue }
            e.use(time)
            return e
        }
        return nil
    }

    func undo(_ id: UUID, state: inout DoppAutoState, now: Date) -> Bool {
        if let i = state.entries.firstIndex(where: { $0.chatUndo?.id == id }), let old = state.entries[i].chatUndo {
            let entry = state.entries[i]
            let when = DoppWhen(date: old.due, hasTime: old.hasTime, guessed: old.guessed)
            guard !entry.undone, let r = entry.reminder, let time = store.time(r), store.owns(r),
                let due = entry.due, time.hasTime == entry.hasTime,
                calendar.isDate(time.due, equalTo: due, toGranularity: entry.hasTime ? .minute : .day),
                time.alarm == entry.schedule?.alarm || (entry.restoredPast && time.alarm == nil),
                let updated = move(
                    entry, from: time, to: when, advance: old.schedule?.advance, pickedAt: now, undo: old, now: now)
            else { return false }
            state.entries[i] = updated
            return true
        }
        guard let i = state.entries.firstIndex(where: { $0.id == id }), !state.entries[i].undone else { return false }
        var e = state.entries[i]
        switch e.outcome {
        case .added:
            let time = e.reminder.flatMap(store.time)
            if let time { e.use(time, changedAt: now, calendar: calendar) }
            if let r = e.reminder, store.status(r) != .missing {
                guard write(.remove, { try store.remove(r) }) != nil else { return false }
            }
            e.ending = .init(at: now, completed: false, alarm: time?.alarm ?? e.ending?.alarm)
            e.chatUndo = nil
        case .moved:
            guard let r = e.reminder, let due = e.previousDue, let time = store.time(r) else {
                failed(.move)
                return false
            }
            let t = state.entries.firstIndex(where: { $0.id == e.target })
            var original = t.map { state.entries[$0] } ?? e
            original.use(time, changedAt: now, calendar: calendar)
            let when = DoppWhen(date: due, hasTime: e.previousHasTime ?? true, guessed: false)
            guard
                let updated = move(
                    original, from: time, to: when, advance: original.schedule?.advance, pickedAt: now, now: now)
            else { return false }
            if let t { state.entries[t] = updated }
        case .completed:
            if let target = e.target, state.entries.contains(where: { $0.id == target && $0.ending?.completed == true })
            {
                guard restore(target, state: &state, now: now, undoing: true) else { return false }
            } else {
                guard let r = e.reminder, write(.complete, { try store.setCompleted(r, false) }) != nil else {
                    return false
                }
            }
        case .listed:
            e.ending = .init(at: now, completed: false, alarm: nil)
        case .question: break
        }
        e.undone = true
        state.entries[i] = e
        state.seeEntry(id)
        return true
    }

    func done(_ id: UUID, state: inout DoppAutoState, now: Date) -> Bool {
        guard let i = state.entries.firstIndex(where: { $0.id == id }), state.entries[i].outcome == .added,
            !state.entries[i].undone, let r = state.entries[i].reminder
        else { return false }
        let status = store.status(r)
        if status == .unavailable { failed(.access) }
        guard status == .open || status == .completed else { return status == .missing }
        let record = store.record(r)
        if status == .open, write(.complete, { try store.setCompleted(r, true) }) == nil { return false }
        if let record { state.entries[i].use(record, now: now, calendar: calendar) }
        if state.entries[i].ending == nil {
            state.entries[i].ending = .init(at: record?.completedAt ?? now, completed: true, alarm: record?.time?.alarm)
        }
        state.entries[i].chatUndo = nil
        return true
    }

    func restore(_ id: UUID, state: inout DoppAutoState, now: Date, pickedAt: Date? = nil, undoing: Bool = false)
        -> Bool
    {
        guard let i = state.entries.firstIndex(where: { $0.id == id }) else { return false }
        var entry = state.entries[i]
        guard let ending = entry.ending else { return !entry.undone }
        guard undoing || entry.recoverable(at: pickedAt ?? now) else { return false }
        if entry.outcome == .added {
            guard let due = entry.due, store.authorized else {
                failed(.access)
                return false
            }
            if let other = existing(entry, state: state, sameSender: false), other.id != id {
                state.entries[i].ending = nil
                state.entries[i].undone = true
                state.entries[i].target = other.id
                return true
            }
            let status = entry.reminder.map(store.status) ?? .missing
            if status == .unavailable {
                failed(.access)
                return false
            }
            if status != .open {
                let notes = Self.notes(entry, body: reminderBody(entry, original: entry.title))
                let when = DoppWhen(date: due, hasTime: entry.hasTime, guessed: entry.guessed)
                if let schedule = entry.schedule {
                    entry.schedule = .make(schedule.advance, due: due, allDayTime: schedule.allDayTime, now: now)
                }
                let ring =
                    entry.schedule?.alarm ?? ending.alarm.flatMap { $0 > now ? $0 : nil } ?? alarm(entry, when, now)
                guard
                    let reminder = write(
                        status == .completed ? .complete : .add,
                        {
                            try store.putBack(
                                status == .completed ? entry.reminder : nil, title: entry.title, notes: notes, due: due,
                                hasTime: entry.hasTime, alarm: future(when, now) && ring > now ? ring : nil)
                        })
                else { return false }
                entry.reminder = reminder
                if status == .missing { entry.written = Self.mark(notes) }
            }
        }
        entry.undone = false
        entry.ending = nil
        entry.restoredAt = now
        entry.pickedAt = pickedAt ?? now
        state.entries[i] = entry
        for k in state.entries.indices where state.entries[k].target == id && state.entries[k].outcome == .completed {
            state.entries[k].undone = true
        }
        return true
    }

    func remind(_ id: UUID, fromPhone: Bool = false, state: inout DoppAutoState, now: Date) -> DoppChatResult? {
        guard let i = state.entries.firstIndex(where: { $0.id == id }),
            state.entries[i].canRemind(at: now, calendar: calendar, fromPhone: fromPhone),
            state.memory.appForNotice(state.entries[i].package, state.entries[i].profile, state.entries[i].isCurrent)?
                .priority != .excluded
        else { return nil }
        var draft = state.entries[i]
        draft.outcome = .added
        if let there = existing(draft, state: state, sameSender: true) {
            state.entries[i].undone = true
            state.entries[i].target = there.id
            return .existing(there)
        }
        guard let made = add(draft, body: draft.title, now: now), made.reminder != nil else {
            return .notSaved
        }
        state.entries[i] = made
        state.seeEntry(id)
        return .added(made)
    }

    func turnHalf(_ id: UUID, state: inout DoppAutoState, now: Date) -> Bool {
        guard let i = state.entries.firstIndex(where: { $0.id == id }), let r = state.entries[i].reminder,
            let turned = Self.otherHalf(state.entries[i], now: now, calendar: calendar)
        else { return false }
        let entry = state.entries[i]
        if entry.schedule != nil { return reschedule(id, at: turned, state: &state, now: now) }
        var ring = alarm(entry, DoppWhen(date: turned, hasTime: true, guessed: false), now)
        if entry.package == Self.chatPackage, let current = store.time(r), let alarm = current.alarm,
            alarm <= current.due
        {
            let shifted = turned.addingTimeInterval(alarm.timeIntervalSince(current.due))
            if shifted > now { ring = shifted }
        }
        guard write(.move, { try store.move(r, due: turned, hasTime: true, alarm: ring) }) != nil else { return false }
        state.entries[i].rememberTime(before: turned, timed: true, at: now)
        state.entries[i].pickedAt = now
        state.entries[i].due = turned
        state.entries[i].guessed = false
        return true
    }

    func chat(_ request: DoppChatRequest, state: inout DoppAutoState, now: Date) -> DoppChatResult {
        if let edit = request.edit { return editReminder(request, edit: edit, state: &state, now: now) }
        let draft = DoppAutoEntry(
            source: "chat." + UUID().uuidString, package: Self.chatPackage, app: "Dopp", sender: "",
            title: request.title, kind: .deadline, outcome: .added, due: request.when.date,
            hasTime: request.when.hasTime,
            guessed: request.when.guessed, date: now)
        if let there = existing(draft, state: state, sameSender: false) { return .existing(there) }
        guard let made = add(draft, body: request.text, now: now, ringAt: request.when.alarm), made.reminder != nil
        else {
            return .notSaved
        }
        state.entries.insert(made, at: 0)
        return .added(made)
    }

    private func editReminder(
        _ request: DoppChatRequest, edit: DoppChatRequest.Edit, state: inout DoppAutoState, now: Date
    ) -> DoppChatResult {
        let slot = DoppWhen.originalSchedule(
            edit.words, base: now, calendar: calendar,
            changing: edit.advance == nil && !edit.nextDay, named: request.title)
        let local = slot.clock?.calendar(in: calendar) ?? calendar
        let words = request.title.lowercased().split(whereSeparator: \.isWhitespace)
        var matches = [(index: Int, entry: DoppAutoEntry, time: DoppReminderTime)]()
        for (i, e) in state.entries.enumerated() where e.outcome == .added && !e.undone && e.ending == nil {
            let title = e.title.lowercased()
            guard words.allSatisfy({ word in Self.matterForms(String(word)).contains { title.contains($0) } }),
                let id = e.reminder, let time = store.time(id), store.owns(id)
            else { continue }
            if let clock = slot.clock, !time.hasTime || !clock.matches(time.due, calendar: calendar) { continue }
            if !slot.days.isEmpty && !slot.days.contains(where: { local.isDate($0, inSameDayAs: time.due) }) {
                continue
            }
            var current = e
            current.use(time, changedAt: now, calendar: calendar)
            matches.append((i, current, time))
        }
        guard let match = matches.first else { return .missing }
        guard matches.count == 1 else { return .choose(matches.map { $0.entry }) }
        let entry = match.entry
        let time = match.time
        var when = DoppWhen(date: entry.due ?? time.due, hasTime: time.hasTime, guessed: entry.guessed)
        if edit.advance == nil {
            if edit.nextDay {
                guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: time.due) else { return .moveFailed }
                when.date = tomorrow
            } else {
                guard
                    let destination = DoppWhen.resolve(
                        edit.words, base: now, calendar: calendar, changed: true, keeping: time.due)
                else { return .moveFailed }
                when = destination
                if !when.hasTime || slot.keepsTime {
                    guard
                        let day = calendar.date(
                            bySettingHour: calendar.component(.hour, from: time.due),
                            minute: calendar.component(.minute, from: time.due), second: 0, of: destination.date)
                    else { return .moveFailed }
                    when = .init(date: day, hasTime: time.hasTime, guessed: entry.guessed)
                }
            }
            guard future(when, now) else { return .past }
            if when.date == time.due && when.hasTime == time.hasTime { return .existing(entry) }
        } else if edit.advance == entry.schedule?.advance {
            return .existing(entry)
        }
        let undo = DoppAutoEntry.ChatUndo(
            id: UUID(), due: entry.due ?? time.due, hasTime: time.hasTime, guessed: entry.guessed,
            alarm: time.alarm, schedule: entry.schedule)
        let minutes = edit.advance ?? entry.advance(for: time.alarm) ?? 0
        guard var updated = move(entry, from: time, to: when, advance: minutes, pickedAt: now, now: now)
        else { return .moveFailed }
        updated.chatUndo = undo
        state.entries[match.index] = updated
        return .edited(updated, undo.id)
    }

    nonisolated static func otherHalf(_ e: DoppAutoEntry, now: Date, calendar: Calendar = .current) -> Date? {
        guard e.guessed, e.hasTime, e.outcome == .added, !e.undone, let due = e.due else { return nil }
        let turned = calendar.date(
            bySettingHour: (calendar.component(.hour, from: due) + 12) % 24,
            minute: calendar.component(.minute, from: due), second: 0, of: due)
        return turned.flatMap { $0 > now ? $0 : nil }
    }

    nonisolated static func matterWords(_ title: String) -> Set<String> {
        let ignored: Set<String> = [
            "제출", "올리기", "보내기", "시간", "일정", "예약", "변경", "납부", "약속", "요청", "안내", "확인", "이수", "취소", "연기",
            "appointment", "cancel", "canceled", "cancelled", "cancellation", "postpone", "postponed", "postponement",
            "change", "changes", "changed", "reschedule", "rescheduled", "move", "moved",
            "with", "the", "for", "to", "at", "in", "on", "an", "a", "and", "of", "by",
        ]
        var words = Set<String>()
        for raw in title.split(whereSeparator: \.isWhitespace) {
            let word = String(raw).trimmingCharacters(in: .punctuationCharacters).lowercased()
            if !word.isEmpty && ignored.isDisjoint(with: matterForms(word)) { words.insert(word) }
        }
        return words
    }

    nonisolated static func matterForms(_ word: String) -> [String] {
        guard word.count > 2, let last = word.last, "을를이가은는와의에".contains(last) else { return [word] }
        return [word, String(word.dropLast())]
    }

    nonisolated static func sameMatter(_ a: String, _ b: String) -> Bool {
        let left = matterWords(a)
        let right = matterWords(b)
        if left.isEmpty || right.isEmpty {
            return a.trimmingCharacters(in: .whitespaces) == b.trimmingCharacters(in: .whitespaces)
        }
        func matches(_ word: String, _ candidate: String) -> Bool {
            if word == candidate { return true }
            let (short, long) = word.count < candidate.count ? (word, candidate) : (candidate, word)
            let compound = short.count > 2 || (short.count == 2 && short.allSatisfy { "가"..."힣" ~= $0 })
            return compound && short.allSatisfy(\.isLetter) && long.contains(short)
        }
        func covered(_ words: Set<String>, by other: Set<String>) -> Bool {
            words.allSatisfy { word in
                other.contains { candidate in
                    matterForms(word).contains { form in matterForms(candidate).contains { matches(form, $0) } }
                }
            }
        }
        return covered(left, by: right) || covered(right, by: left)
    }

    nonisolated static func sameTask(_ a: String, _ b: String) -> Bool {
        guard sameMatter(a, b) else { return false }
        let handing: Set<String> = ["제출", "올리기", "보내기", "납부", "이수"]
        let due: Set<String> = ["마감", "마감일", "기한", "공지"]
        func hands(_ title: String) -> Bool {
            title.split(whereSeparator: \.isWhitespace).contains {
                !handing.isDisjoint(with: matterForms(String($0).trimmingCharacters(in: .punctuationCharacters)))
            }
        }
        guard hands(a) != hands(b) else { return true }
        let (handed, other) = hands(a) ? (a, b) : (b, a)
        guard let deed = other.split(whereSeparator: \.isWhitespace).last.map(String.init) else { return true }
        return matterWords(deed).subtracting(due).isEmpty || sameMatter(handed, deed)
    }

    nonisolated static func shortTitle(_ title: String) -> String {
        let head = title.prefix(40)
        func english(_ c: Character) -> Bool { (c.isASCII && (c.isLetter || c.isNumber)) || "'’-".contains(c) }
        if let last = head.last, english(last), let next = title.dropFirst(40).first, english(next),
            let space = head.lastIndex(where: \.isWhitespace)
        {
            return String(head[..<space]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(head).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func title(
        _ proposed: String, sender: String, body: String, kind: DoppKind? = nil,
        speaker: String? = nil
    ) -> String {
        let clean = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = clean.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?~"))
        let sentence =
            bare.range(
                of:
                    #"(?:하자|만나자|먹자|(?:^|\s)(?:가자|보자)|[해어아]보자|세요|해요|아요|어요|예요|게요|네요|래요|니다|한다|있다|도록|라고|다고|을까|볼까|할까|[가-힣]줘|(?:^|\s)줘)$"#,
                options: .regularExpression) != nil
        let onlySender =
            !sender.isEmpty && (plain(bare) == plain(sender) || speaker.map { plain(bare) == plain($0) } == true)
        if !sender.isEmpty, sentence || onlySender || bare.isEmpty {
            switch kind {
            case .appointment, .changed: return shortTitle(L10n.render("\(sender) 약속"))
            case .deadline: return shortTitle(L10n.render("\(sender) 요청"))
            default: break
            }
        }
        if !clean.isEmpty { return shortTitle(clean) }
        let flat = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let joined = sender.isEmpty ? flat : sender + ": " + flat
        return shortTitle(joined)
    }

    func pastDay(_ when: DoppWhen, _ base: Date) -> Bool {
        calendar.startOfDay(for: when.date) < calendar.startOfDay(for: base)
    }

    func future(_ when: DoppWhen, _ now: Date) -> Bool {
        when.hasTime ? when.date > now : calendar.startOfDay(for: when.date) >= calendar.startOfDay(for: now)
    }

    func alarm(_ e: DoppAutoEntry, _ when: DoppWhen, _ now: Date) -> Date {
        let rings = DoppRings.times(e, due: when.date, hasTime: when.hasTime, plan: plan, calendar: calendar)
        return DoppRings.appleAlarm(rings, hasTime: when.hasTime, now: now)?.at ?? when.date
    }

    typealias PreviousRings = (entry: DoppAutoEntry, plan: DoppRingPlan, calendar: Calendar)

    private func move(
        _ original: DoppAutoEntry, from time: DoppReminderTime, to when: DoppWhen, advance: Int?,
        allDayTime: Date? = nil, pickedAt: Date? = nil, previous: [DoppAutoEntry.Previous]? = nil,
        undo: DoppAutoEntry.ChatUndo? = nil, now: Date
    ) -> DoppAutoEntry? {
        guard let reminder = original.reminder else { return nil }
        var entry = original
        let changed = pickedAt ?? now
        if let previous, !previous.isEmpty {
            let combined = previous + (entry.previous ?? [])
            var seen = Set<DoppAutoEntry.Previous>()
            let cutoff = DoppSortedNotice.cutoff(now)
            entry.previous = Array(
                combined.filter { $0.changedAt > cutoff && seen.insert($0).inserted }
                    .sorted { $0.changedAt > $1.changedAt }.prefix(5))
            if entry.due != when.date || entry.hasTime != when.hasTime { entry.restoredAt = nil }
        } else {
            entry.rememberTime(before: when.date, timed: when.hasTime, at: changed, alarm: time.alarm)
        }
        entry.due = when.date
        entry.hasTime = when.hasTime
        entry.guessed = when.guessed
        entry.chatUndo = nil
        if let pickedAt { entry.pickedAt = pickedAt }
        let allDay =
            when.hasTime
            ? nil : (allDayTime ?? original.allDayAlarm(on: when.date, alarm: time.alarm, calendar: calendar))
        entry.schedule = advance.map { .make($0, due: when.date, allDayTime: allDay, now: now) }
        if let undo { entry.schedule = undo.schedule }
        let ring = undo?.alarm ?? entry.schedule?.alarm ?? alarm(entry, when, now)
        let moved =
            time.hasTime != when.hasTime
            || !calendar.isDate(time.due, equalTo: when.date, toGranularity: when.hasTime ? .minute : .day)
        if !future(when, now) && moved {
            entry.restoredAt = now
            guard
                write(
                    .move,
                    {
                        try store.putBack(
                            reminder, title: entry.title, notes: "", due: when.date, hasTime: when.hasTime, alarm: nil)
                    }) != nil
            else { return nil }
        } else if moved || (time.alarm != ring && !entry.restoredPast) {
            guard
                write(
                    .move,
                    {
                        try store.move(
                            reminder, due: when.date, hasTime: when.hasTime, alarm: ring, schedule: entry.schedule,
                            pickedAt: entry.pickedAt)
                    }) != nil
            else { return nil }
        }
        return entry
    }

    func reschedule(
        _ id: UUID, at: Date? = nil, advance: Int? = nil, fromPhone: Bool = false,
        pickedAt: Date? = nil, prior: DoppAutoEntry.Previous? = nil, previous: [DoppAutoEntry.Previous]? = nil,
        state: inout DoppAutoState, now: Date
    ) -> Bool {
        guard let i = state.entries.firstIndex(where: { $0.id == id }), state.entries[i].outcome == .added,
            !state.entries[i].undone, let reminder = state.entries[i].reminder,
            let record = store.record(reminder), !record.completed, let time = record.time, store.owns(reminder)
        else {
            failed(.move)
            return false
        }
        var entry = state.entries[i]
        guard let current = entry.use(record, now: now, calendar: calendar) else { return false }
        if fromPhone, let pickedAt, let newer = entry.pickedAt, newer > pickedAt { return true }
        let keepNewer = fromPhone && pickedAt.map { (entry.noticeAt ?? .distantPast) > $0 } == true
        if let advance, !(0...1440).contains(advance) { return false }
        let minutes = advance ?? entry.advance(for: time.alarm) ?? 0
        if !fromPhone {
            if let at, at <= now { return false }
            if let prior, !entry.earlier(at: now).contains(prior) { return false }
        }
        let when =
            keepNewer
            ? DoppWhen(date: current.due, hasTime: current.hasTime, guessed: entry.guessed)
            : DoppWhen(
                date: prior?.due ?? at ?? current.due, hasTime: prior?.hasTime ?? (at != nil || entry.hasTime),
                guessed: prior == nil && at == nil && entry.guessed)
        guard
            let updated = move(
                entry, from: time, to: when, advance: minutes, allDayTime: keepNewer ? nil : prior?.allDayTime,
                pickedAt: pickedAt ?? now, previous: previous, now: now)
        else { return false }
        state.entries[i] = updated
        return true
    }

    @discardableResult func refresh(_ state: inout DoppAutoState, now: Date) -> [String: DoppReminderTime] {
        guard store.authorized else { return [:] }
        var times = [String: DoppReminderTime]()
        for i in state.entries.indices where state.entries[i].outcome == .added {
            var entry = state.entries[i]
            guard let id = entry.reminder, !entry.undone else { continue }
            guard let record = store.record(id) else { continue }
            if let current = entry.use(record, now: now, calendar: calendar) {
                if !record.completed { times[id] = current }
                if !record.completed, !entry.restoredPast, let alarm = current.alarm, alarm != record.time?.alarm,
                    store.owns(id),
                    write(
                        .move,
                        {
                            try store.move(
                                id, due: current.due, hasTime: current.hasTime, alarm: alarm, schedule: entry.schedule,
                                pickedAt: entry.pickedAt)
                        }) == nil
                {
                    continue
                }
            }
            if record.completed {
                if entry.ending == nil {
                    entry.ending = .init(
                        at: record.completedAt ?? record.modified ?? now, completed: true, alarm: record.time?.alarm)
                    entry.chatUndo = nil
                    state.seeEntry(entry.id)
                }
            } else if entry.ending?.completed == true {
                entry.ending = nil
                entry.restoredAt = record.modified ?? now
            }
            if let last = entry.previous?.last, last.changedAt <= DoppSortedNotice.cutoff(now) {
                let kept = entry.earlier(at: now)
                entry.previous = kept.isEmpty ? nil : kept
            }
            if entry != state.entries[i] { state.entries[i] = entry }
        }
        return times
    }

    func rering(_ e: DoppAutoEntry, now: Date, from old: PreviousRings) -> Bool {
        guard e.outcome == .added, !e.undone, let r = e.reminder,
            store.owns(r), let time = store.time(r)
        else { return false }
        if e.schedule != nil || (e.usesExactTime && time.hasTime) { return true }
        guard changes(e, time, from: old, now: now) else { return true }
        let next = alarm(e, DoppWhen(date: time.due, hasTime: time.hasTime, guessed: false), now)
        if let current = time.alarm, abs(current.timeIntervalSince(next)) < 1 { return true }
        return write(.move) { try store.move(r, due: time.due, hasTime: time.hasTime, alarm: next) } != nil
    }

    private func changes(_ e: DoppAutoEntry, _ time: DoppReminderTime, from old: PreviousRings, now: Date) -> Bool {
        guard let alarm = time.alarm else { return false }
        func first(_ entry: DoppAutoEntry, _ due: Date, _ plan: DoppRingPlan, _ calendar: Calendar) -> Date? {
            let rings = DoppRings.times(entry, due: due, hasTime: time.hasTime, plan: plan, calendar: calendar)
            return DoppRings.appleAlarm(rings, hasTime: time.hasTime, now: min(now, alarm))?.at
        }
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: time.due)
        let prior = first(old.entry, time.due, old.plan, old.calendar)
        let local = old.calendar.date(from: parts).flatMap { first(old.entry, $0, old.plan, old.calendar) }
        guard [prior, local].compactMap({ $0 }).contains(where: { abs($0.timeIntervalSince(alarm)) < 60 }) else {
            return false
        }
        return old.calendar.timeZone != calendar.timeZone || first(e, time.due, plan, calendar) != prior
    }

    func remindAt(_ id: UUID, at: Date, fromPhone: Bool = false, state: inout DoppAutoState, now: Date)
        -> DoppAutoEntry?
    {
        guard fromPhone || at > now, let i = state.entries.firstIndex(where: { $0.id == id }),
            state.entries[i].takesTime,
            state.memory.appForNotice(state.entries[i].package, state.entries[i].profile, state.entries[i].isCurrent)?
                .priority != .excluded
        else { return nil }
        var draft = state.entries[i]
        draft.outcome = .added
        draft.due = at
        draft.hasTime = true
        draft.guessed = false
        draft.exact = true
        guard let made = add(draft, body: draft.title, now: now), made.reminder != nil else { return nil }
        state.entries[i] = made
        state.seeEntry(id)
        return made
    }

    nonisolated static func plain(_ title: String) -> String {
        var value = title.lowercased()
        for word in ["시간", "일정", "예약", "변경", "취소", "연기"] { value = value.replacingOccurrences(of: word, with: "") }
        return String(value.filter { $0.isLetter || $0.isNumber })
    }

    private func match(
        _ reading: DoppReading, text: String, _ n: DoppIncoming, _ state: DoppAutoState,
        speaker: String?
    ) -> (index: Int, time: DoppReminderTime, keepsTime: Bool)? {
        let original = DoppWhen.originalSchedule(
            text, base: n.date, calendar: calendar, changing: reading.kind == .changed,
            named: reading.title)
        let originalCalendar = original.clock?.calendar(in: calendar) ?? calendar
        let proposed = Self.plain(reading.title)
        var candidates: [(index: Int, time: DoppReminderTime, score: Int)] = []
        for (i, e) in state.entries.enumerated() {
            guard e.outcome == .added, !e.undone, e.package == n.package, e.profile == n.profile, e.sender == n.sender,
                let r = e.reminder, let time = store.time(r), store.owns(r)
            else { continue }
            if !original.days.isEmpty,
                !original.days.contains(where: { originalCalendar.isDate($0, inSameDayAs: time.due) })
            {
                continue
            }
            if let clock = original.clock {
                if time.hasTime {
                    if !clock.matches(time.due, calendar: calendar) { continue }
                } else if reading.kind != .cancelled || original.days.isEmpty {
                    continue
                }
            }
            let words = e.title.split(whereSeparator: \.isWhitespace)
            var score = !proposed.isEmpty && Self.plain(e.title) == proposed ? 2 : 0
            if !words.isEmpty && words.allSatisfy({ text.localizedCaseInsensitiveContains(String($0)) }) { score += 1 }
            candidates.append((i, time, score))
        }
        guard let best = candidates.max(by: { $0.score < $1.score }),
            !candidates.contains(where: { $0.index != best.index && $0.score == best.score })
        else { return nil }
        if best.score == 0 {
            let sameSlot =
                reading.kind == .changed && original.clock != nil && !original.days.isEmpty && candidates.count == 1
            guard speaker == nil,
                sameSlot || Self.matterWords(reading.title).isEmpty || proposed.isEmpty
                    || Self.sameMatter(state.entries[best.index].title, reading.title)
            else { return nil }
        }
        return (best.index, best.time, original.keepsTime)
    }
}

struct DoppChatRequest: Equatable, Sendable {
    struct Edit: Equatable, Sendable {
        let words: String
        let advance: Int?
        let nextDay: Bool
    }

    var text: String
    var title: String
    var when: DoppWhen
    var edit: Edit?

    static let please = #"(?:줘(?:요)?|주세요|주셔요|주십시오|주실래요|줄래(?:요)?|(?:줄|주실)\s*수\s*있(?:어(?:요)?|나요|을까(?:요)?))"#
    static let addition = #"(?:넣어|추가해|등록해|만들어|설정해|맞춰|걸어)\s*"# + please
    static let register = #"(?:추가해|등록해|(?:미리\s*)?알림(?:을)?\s*맞춰)\s*"# + please
    static let remember = #"(?:잊지|까먹지)\s*(?:않게|말게|말라고|안\s*하게)"#
    private static let rememberRequest = remember + #"\s*(?:좀\s*)?(?:해|알려)\s*"# + please
    static let notify = #"알려\s*"# + please
    static let reminder = #"(?:미리\s*알림|리마인더|리마인드)"#
    private static let create =
        #"\b(?:(?:set|add|create|make|give|send|schedule)\s+(?:me\s+)?|i\s+(?:need|want|would like)\s+|i['’]d\s+like\s+)(?:a\s+)?reminder\b(?:\s+(?:to|for)\b)?"#
    static let made =
        #"(?:remind\s+(?:me|us)|(?:set|add|create|make|give|send|schedule)\s+(?:me\s+)?(?:a\s+)?reminder)\b"#
    static let notAsked =
        #"(?:\b(?:cannot|never|(?:can|could|did|do|does|will|would)\s+not|(?:ca|could|did|do|does|wo|would)n['’]?t|(?:unable|failed|tried)\s+to)|"#
        + #"^\s*(?:(?:hey|hi|hello|dopp|so|but|and|ok|okay|um)\b[\s,]*)*(?:(?:i|we|you)(?:\s+(?:already|just))?(?=\s+set\b)|"#
        + #"(?:why(?!\s+(?:not|don['’]?t)\b)|who|did|does|(?:did|does)n['’]?t\s+(?:you|it)|how\s+come|"#
        + #"(?:how(?:\s+\w+)?|when)\s+(?:will|would|did|do|does|can|could|should))\b[^.?!,]*))\s+"# + made
    static let reported =
        #"^\s*reminder\b(?:\s+(?:for|at|on))*\s+(?:(?:is|was|did|does|has|ca|wo)(?:n['’]?t|\s+not)|(?:is|was)\s+(?:missing|gone|wrong|late)|"#
        + #"not(?!\s+to\b)|never|cannot|keeps|failed|disappeared|vanished|missing)\b"#
    private static let heading = #"^\s*reminder\b\s*(?:(?:to|for)\b\s*)?[:：]?\s*"#
    private static let politely = #"(?:(?:please|can\s+you|could\s+you|would\s+you|will\s+you)\s+)*"#
    private static let naming =
        #"^\s*"# + politely
        + #"(?:set|add|create|make|schedule)\s+(?:an?\s+)?(?!(?:my|the|this|that|these|those|all|every)\b)(?=(?:\S+\s+){1,8}reminder\b)"#
    private static let ending =
        #"^(?!.*\b(?:show|delete|cancel|remove|change|move|edit|update|reschedule|postpone|clear|list|check|see|find|read|open|complete|stop|any|is|are|was|were|do|did|does|have|has|what|what['’]s|when|where|which|who|how|why|if|whether)\b).*\breminder(?:\s+please)?\s*[.!]*\s*$"#
    private static let asks = [
        notify, reminder, register, rememberRequest, #"까먹지|\bremind\s+(?:me|us)\b"#, create, heading, naming, ending,
    ].joined(separator: "|")
    private static let noise = [
        create, heading, naming, register, addition,
        reminder + #"(?:\s*(?:으로|로|에|을|를|좀|해\s*\#(please)|해|설정|부탁(?:해요?|합니다)?))*"#,
        rememberRequest, remember,
        #"(?:좀\s*)?"# + notify,
        #"\bremind\s+(?:me|us)(?:\s+to)?\b|\bplease\b"#,
        #"\breminder(?:\s+(?:to|for|at|on))?\s*[.!?]*\s*$"#,
    ]

    private static let asking =
        #"(?:줄래(?:요)?|주실래(?:요)?|(?:줄|주실)\s*수\s*(?:있|없)(?:어(?:요)?|나(?:요)?|을까(?:요)?|으세요|으신가요|니|냐)|"#
        + #"주(?:시)?면\s*안\s*(?:돼|될까|되나|되니)(?:요)?|줬으면\s*(?:좋겠(?:어|다|네)|해)(?:요)?)[\s.!~?？]*$"#

    static func editing(_ lower: String) -> Bool {
        guard
            lower.range(
                of:
                    #"(?:바꿔|바꿨|옮겨|미뤄|(?:바꾸|옮기|미루)(?!기)|늦춰|당겨|조정해|변경해|수정해|\b(?:move|shift|reschedule|postpone|change|update|edit)\b|^\s*\#(politely)set\s+(?:the|my)\b)"#,
                options: .regularExpression) != nil
        else { return false }
        return lower.range(
            of: [made, addition, notify, rememberRequest, create, heading].joined(separator: "|"),
            options: .regularExpression) == nil
    }

    static func editRequest(_ original: String, lower said: String, now: Date, calendar: Calendar = .current) -> Self? {
        func matches(_ pattern: String, in value: String) -> Bool {
            value.range(of: pattern, options: .regularExpression) != nil
        }
        func strip(_ pattern: String, from value: String) -> String {
            value.replacingOccurrences(of: pattern, with: " ", options: .regularExpression).trimmingCharacters(
                in: .whitespacesAndNewlines)
        }
        var lower = said.replacingOccurrences(of: asking, with: "줘", options: .regularExpression)
        if matches(#"^\s*(?:please\s+)?(?:can|could|would|will)\s+you\s"#, in: lower) {
            lower = strip(#"[\s.!?？]+$"#, from: strip(#"^\s*"# + politely, from: lower))
        }
        guard !matches(notAsked, in: lower), !matches(reported, in: lower),
            !matches(
                #"[?？“”‘「」『』"\n]|(?:라고|다고|달라|달래|다던|했대|했어|하지\s*마|말아|말라|하지\s*않|왜|어떻게|언제|누가|될까|나요|까요|줄래|주실래|수\s*있)|\b(?:not|never|don['’]?t|said|says|asked|told|if|whether|why|when|how|should|could|would)\b"#,
                in: lower)
        else { return nil }
        let command = #"(?:바꿔|옮겨|미뤄|늦춰|당겨|조정해|변경해|수정해)(?:\s*\#(please))?[\s.!~]*$"#
        let english =
            #"^\s*(?:please\s+)?(?:(?:move|shift|reschedule|postpone|change|update|edit)\s+|set\s+(?=(?:the|my)\b))"#
        var words: String
        if matches(command, in: lower) {
            words = strip(command, from: lower)
            guard matches(#"(?:로|에|만|뒤|후|전)\s*(?:좀\s*)?$"#, in: words) else { return nil }
        } else if matches(english, in: lower) {
            words = strip(#"\s*(?:please)?[.!]*$"#, from: strip(english, from: lower))
            guard matches(#"\b(?:to|for)\s+\S"#, in: words) else { return nil }
        } else {
            return nil
        }
        var advance: Int?
        let onTime = #"(?:제시간|정각)(?:에만|에|만)?|\b(?:on time|at the time)(?: only)?\b"#
        let next = #"다음\s*날|\bthe next day\b"#
        let nextDay = matches(next, in: words)
        if let range = words.range(of: DoppWhen.relativePattern, options: .regularExpression) {
            guard let minutes = DoppWhen.advanceMinutes(String(words[range])) else { return nil }
            advance = minutes
            words = strip(DoppWhen.relativePattern, from: words)
        } else if matches(onTime, in: words) {
            advance = 0
            words = strip(onTime, from: words)
        } else if nextDay {
            words = strip(next, from: words)
        }
        words = strip(#"(?:으?로|에)?\s*(?:좀)?$"#, from: words)
        let when = DoppWhen.resolve(words, base: now, calendar: calendar, changed: true)
        guard advance != nil || nextDay || when != nil else { return nil }
        var subject = DoppWhen.withoutSchedule(words, base: now, calendar: calendar)
        subject = strip(
            #"(?:미리\s*알림|리마인더|알림|시각|시간|일정)(?:[을를은는이의]|으로|로)?|\b(?:my|the|a|an|reminder|alert|notification|from|to|at|on|for|of|time|please)\b|['’]s\b"#,
            from: subject)
        subject = strip(#"(?:^|\s)(?:돞아|에서|대신|말고|좀|을|를|으로|로|에|의)(?=\s|$)"#, from: subject)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
        let slot = DoppWhen.originalSchedule(
            words, base: now, calendar: calendar, changing: advance == nil && !nextDay, named: subject)
        guard !subject.isEmpty || slot.clock != nil || !slot.days.isEmpty else { return nil }
        return .init(
            text: original, title: subject, when: when ?? .init(date: now, hasTime: false, guessed: false),
            edit: .init(words: words, advance: advance, nextDay: nextDay))
    }

    static func parse(_ text: String, now: Date, calendar: Calendar = .current) -> DoppChatRequest? {
        let lower = text.lowercased()
        guard lower.range(of: asks, options: .regularExpression) != nil,
            let when = DoppWhen.resolve(text, base: now, calendar: calendar, allowRelative: true),
            when.hasTime
                ? (when.alarm ?? when.date) > now : calendar.startOfDay(for: when.date) >= calendar.startOfDay(for: now)
        else { return nil }
        let subject = text.replacingOccurrences(
            of: DoppWhen.relativePattern, with: " ", options: [.regularExpression, .caseInsensitive])
        var rest = DoppWhen.withoutSchedule(subject, base: now, calendar: calendar)
        for pattern in noise {
            rest = rest.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        rest = rest.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,!?~:："))
            .replacingOccurrences(of: #"^to\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        rest = rest.replacingOccurrences(of: #"\s*있다고$"#, with: "", options: .regularExpression)
        rest = rest.replacingOccurrences(of: #"(?:으)?라고$"#, with: "기", options: .regularExpression)
        rest = rest.replacingOccurrences(of: #"다고$"#, with: "다", options: .regularExpression)
        let title = rest.isEmpty ? L10n.render("미리 알림") : DoppDecider.shortTitle(rest)
        return DoppChatRequest(text: text, title: title, when: when)
    }
}

enum DoppAutoWords {
    private static func formatter(_ format: (String, String), calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        let korean = L10n.language == .korean
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: korean ? "ko_KR" : "en_US")
        f.dateFormat = korean ? format.0 : format.1
        return f
    }

    static func when(_ date: Date, hasTime: Bool, calendar: Calendar = .current, device: Locale = .current) -> String {
        let day = formatter(("M월 d일 (E)", "EEE, MMM d"), calendar: calendar).string(from: date)
        return hasTime
            ? day + (L10n.language == .korean ? " " : ", ") + time(date, calendar: calendar, device: device) : day
    }

    private static func wholeDay(_ device: Locale) -> Bool {
        [.zeroToTwentyThree, .oneToTwentyFour].contains(device.hourCycle)
    }

    static func time(_ date: Date, calendar: Calendar = .current, device: Locale = .current) -> String {
        formatter(wholeDay(device) ? ("HH:mm", "HH:mm") : ("a h:mm", "h:mm a"), calendar: calendar).string(from: date)
    }

    static func guess(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.component(.minute, from: date) == 0, !wholeDay(.current) {
            return L10n.render("\(formatter(("a h시", "h a"), calendar: calendar).string(from: date))로 봤어요.")
        }
        return L10n.render("\(time(date, calendar: calendar))으로 봤어요.")
    }

    static func banner(_ e: DoppAutoEntry, calendar: Calendar = .current) -> String? {
        guard let due = e.due else { return nil }
        let stamp = when(due, hasTime: e.hasTime, calendar: calendar)
        switch e.outcome {
        case .added:
            let line = L10n.render("\(stamp), 미리 알림에 추가했어요")
            return e.guessed ? line + "\n" + guess(due, calendar: calendar) : line
        case .moved: return L10n.render("\(stamp), 미리 알림 시각을 바꿨어요")
        case .completed: return L10n.render("미리 알림을 완료로 표시했어요")
        case .listed, .question: return nil
        }
    }

    @MainActor static func digest(
        _ state: DoppAutoState, now: Date, open: (DoppAutoEntry) -> Bool, waiting: (DoppAutoEntry) -> Bool,
        calendar: Calendar = .current
    ) -> String? {
        let today = state.entries.filter { e in
            e.outcome == .added && !e.undone && e.due.map { calendar.isDate($0, inSameDayAs: now) } == true && open(e)
        }.sorted { ($0.due ?? now) < ($1.due ?? now) }
        let people = state.entries.filter {
            state.memory.appForNotice($0.package, $0.profile, $0.isCurrent)?.priority != .excluded
                && $0.outcome == .question && !$0.undone && waiting($0)
        }
        var lines = today.map { e in e.hasTime ? time(e.due ?? now, calendar: calendar) + " " + e.title : e.title }
        if !people.isEmpty {
            var names = [String]()
            for e in people where !names.contains(e.sender) { names.append(e.sender) }
            lines.append(L10n.render("답을 기다리는 대화: \(names.prefix(4).joined(separator: ", "))"))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func summary(_ readings: [(DoppNotice, DoppReading, DoppAutoEntry?)], calendar: Calendar = .current)
        -> String
    {
        var plans = [String]()
        var questions = [String]()
        var news = [String]()
        for (item, reading, entry) in readings {
            let name = DoppDecider.title(reading.title, sender: item.title, body: item.body)
            switch reading.kind {
            case .appointment, .deadline, .changed, .cancelled:
                let when: DoppWhen?
                if let entry {
                    when = entry.due.map { DoppWhen(date: $0, hasTime: entry.hasTime, guessed: entry.guessed) }
                } else if reading.kind == .deadline {
                    when = DoppWhen.deadline(item.body, base: item.date, calendar: calendar)
                } else {
                    when = DoppWhen.resolve(
                        item.body, base: item.date, calendar: calendar, changed: reading.kind == .changed)
                }
                let mark =
                    reading.kind == .changed ? L10n.render("바뀜") : reading.kind == .cancelled ? L10n.render("취소") : nil
                plans.append(
                    "- "
                        + ([name, when.map { Self.when($0.date, hasTime: $0.hasTime, calendar: calendar) }, mark]
                            .compactMap { $0 }.joined(separator: ", ")))
            case .question:
                questions.append("- " + (item.title.isEmpty ? item.app : item.title) + ": " + name)
            case .update, .chatter:
                news.append("- " + item.app + ": " + name)
            case .promotion, .spam:
                break
            }
        }
        var blocks = [String]()
        if !plans.isEmpty { blocks.append(L10n.render("약속과 마감") + "\n" + plans.joined(separator: "\n")) }
        if !questions.isEmpty { blocks.append(L10n.render("답을 기다리는 대화") + "\n" + questions.joined(separator: "\n")) }
        if !news.isEmpty { blocks.append(L10n.render("소식") + "\n" + news.joined(separator: "\n")) }
        return blocks.joined(separator: "\n\n")
    }
}
